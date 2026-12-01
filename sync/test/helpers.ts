/**
 * Test helpers: signing test tokens, answering the JWKS URL and the Clerk Backend API, and fake devices that
 * speak the protocol over a real WebSocket to the Worker.
 *
 * Production code is untouched: the Worker fetches its key set from CLERK_JWKS_URL as always, and the stub
 * below answers that URL with the public half of a key made for these tests.
 */

import { exports, env } from "cloudflare:workers";
import { SignJWT, exportJWK, generateKeyPair, importJWK, type JWK } from "jose";
import { expect, vi } from "vitest";
import { TEST_PRIVATE_JWK } from "./fixtures/test-key";

export const BASE = "https://sync.browsa.test";
export const ISSUER = env.CLERK_ISSUER;
export const PARTY = "https://browsa.test";

const PUBLIC_JWK: JWK = (() => {
  const { kty, n, e, kid, alg, use } = TEST_PRIVATE_JWK;
  return { kty, n, e, kid, alg, use };
})();

let privateKeyPromise: Promise<CryptoKey> | null = null;
function testPrivateKey(): Promise<CryptoKey> {
  privateKeyPromise ??= importJWK(TEST_PRIVATE_JWK as JWK, "RS256") as Promise<CryptoKey>;
  return privateKeyPromise;
}

/** A key that is NOT in the published key set, for "bad signature" tests. Same kid, so jose tries it. */
export async function strangerKey(): Promise<CryptoKey> {
  const { privateKey } = await generateKeyPair("RS256", { extractable: true });
  return privateKey;
}

export interface TokenOptions {
  sub?: string;
  iss?: string;
  azp?: string | null;
  /** Seconds from now. Negative for an expired token. */
  expiresIn?: number;
  key?: CryptoKey;
}

export async function token(options: TokenOptions = {}): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const claims: Record<string, unknown> = { sid: "sess_test" };
  if (options.azp !== null) claims.azp = options.azp ?? PARTY;
  const jwt = new SignJWT(claims)
    .setProtectedHeader({ alg: "RS256", kid: PUBLIC_JWK.kid! })
    .setIssuer(options.iss ?? ISSUER)
    .setIssuedAt(now - 5)
    .setNotBefore(now - 5)
    .setExpirationTime(now + (options.expiresIn ?? 60));
  if (options.sub !== undefined) jwt.setSubject(options.sub);
  return jwt.sign(options.key ?? (await testPrivateKey()));
}

// ---------------------------------------------------------------------------------------------------------
// Outbound fetch stub: the JWKS URL and the Clerk Backend API.

export type ClerkHandler = (request: Request) => Response | Promise<Response>;
export const clerk = { handler: (async () => new Response("{}", { status: 200 })) as ClerkHandler, calls: [] as Request[] };
export let jwksAvailable = true;
export function setJwksAvailable(value: boolean) {
  jwksAvailable = value;
}

let realFetch: typeof fetch = globalThis.fetch;
/** Installs the stub. Safe to call from every test file: Vitest may restore spies between files. */
export function installFetchStub() {
  if (vi.isMockFunction(globalThis.fetch)) return;
  realFetch = globalThis.fetch;
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = new Request(input, init);
    if (request.url === env.CLERK_JWKS_URL) {
      if (!jwksAvailable) return new Response("unavailable", { status: 500 });
      return Response.json({ keys: [PUBLIC_JWK] });
    }
    if (request.url.startsWith("https://jwks-down.test/")) return new Response("unavailable", { status: 500 });
    if (request.url.startsWith(env.CLERK_API_URL)) {
      clerk.calls.push(request.clone());
      return clerk.handler(request);
    }
    return realFetch(input, init);
  });
}

// ---------------------------------------------------------------------------------------------------------
// Fake devices

let counter = 0;
export function uniqueUser(label = "user"): string {
  counter++;
  return `user_${label}_${Date.now().toString(36)}_${counter}`;
}
export function uid(prefix = "id"): string {
  return `${prefix}-${crypto.randomUUID()}`;
}

export async function openSocket(headers: Record<string, string>, path = "/v1/sync"): Promise<Response> {
  return exports.default.fetch(`${BASE}${path}`, { headers: { Upgrade: "websocket", ...headers } });
}

type Msg = Record<string, any>;
type Rec = { kind: string; id: string; seq: number; deleted: boolean; body: any; fieldSeqs?: any };

export class Device {
  readonly inbox: Msg[] = [];
  private waiters: { predicate: (m: Msg) => boolean; resolve: (m: Msg) => void }[] = [];
  readonly records = new Map<string, Rec>();
  lastSeq = 0;
  epoch: string | null = null;
  live = false;
  closed: { code: number; reason: string } | null = null;
  private closeWaiters: ((c: { code: number; reason: string }) => void)[] = [];

  private constructor(
    readonly name: string,
    readonly user: string,
    readonly ws: WebSocket,
  ) {
    ws.addEventListener("message", (event) => {
      const data = event.data as string;
      if (data === "pong") return;
      const msg = JSON.parse(data) as Msg;
      this.observe(msg);
      const index = this.waiters.findIndex((w) => w.predicate(msg));
      if (index >= 0) {
        const [waiter] = this.waiters.splice(index, 1);
        waiter.resolve(msg);
      } else {
        this.inbox.push(msg);
      }
    });
    ws.addEventListener("close", (event) => {
      this.closed = { code: event.code, reason: event.reason };
      for (const w of this.closeWaiters.splice(0)) w(this.closed);
    });
  }

  static async connect(name: string, user: string, tokenOptions: TokenOptions = {}): Promise<Device> {
    const res = await openSocket({ Authorization: `Bearer ${await token({ sub: user, ...tokenOptions })}` });
    expect(res.status, `${name} should connect`).toBe(101);
    const ws = res.webSocket!;
    ws.accept();
    return new Device(name, user, ws);
  }

  /** Applies records as a client would: newer seq replaces, tombstone deletes. */
  private apply(records: Rec[]) {
    for (const r of records) {
      const key = `${r.kind}/${r.id}`;
      const mine = this.records.get(key);
      if (mine && mine.seq >= r.seq) continue;
      this.records.set(key, r);
      if (r.kind === "marker") this.applyMarker(r);
    }
  }

  private applyMarker(marker: Rec) {
    for (const [key, r] of this.records) {
      if (r.kind !== "history") continue;
      const covered = marker.id === "clear-history" || marker.id === `remove-history:${r.id}`;
      if (covered && r.body.lastVisitedAt <= marker.body.before) this.records.delete(key);
    }
  }

  private observe(msg: Msg) {
    switch (msg.type) {
      case "welcome":
        this.epoch = msg.epoch;
        if (msg.resync) {
          this.records.clear();
          this.lastSeq = 0;
        }
        break;
      case "page":
        if (msg.reset) this.records.clear();
        this.apply(msg.records);
        this.lastSeq = msg.through;
        this.live = !msg.more;
        break;
      case "changes":
      case "ack":
        this.apply(msg.records);
        if (this.live) for (const r of msg.records as Rec[]) this.lastSeq = Math.max(this.lastSeq, r.seq);
        break;
    }
  }

  send(msg: unknown) {
    this.ws.send(typeof msg === "string" ? msg : JSON.stringify(msg));
  }

  next(predicate: ((m: Msg) => boolean) | string = () => true, timeoutMs = 3000): Promise<Msg> {
    const test = typeof predicate === "string" ? (m: Msg) => m.type === predicate : (predicate as (m: Msg) => boolean);
    const index = this.inbox.findIndex(test);
    if (index >= 0) return Promise.resolve(this.inbox.splice(index, 1)[0]);
    return new Promise((resolve, reject) => {
      const waiter = { predicate: test, resolve };
      this.waiters.push(waiter);
      setTimeout(() => {
        const i = this.waiters.indexOf(waiter);
        if (i >= 0) {
          this.waiters.splice(i, 1);
          reject(new Error(`${this.name}: timed out waiting for a message`));
        }
      }, timeoutMs);
    });
  }

  waitClosed(timeoutMs = 3000): Promise<{ code: number; reason: string }> {
    if (this.closed) return Promise.resolve(this.closed);
    return new Promise((resolve, reject) => {
      this.closeWaiters.push(resolve);
      setTimeout(() => reject(new Error(`${this.name}: socket did not close`)), timeoutMs);
    });
  }

  /** hello, then pull every page until live. Returns the welcome message. */
  async sync(options: { lastSeq?: number; epoch?: string | null } = {}): Promise<Msg> {
    this.send({ type: "hello", protocol: 1, lastSeq: options.lastSeq ?? this.lastSeq, epoch: options.epoch ?? this.epoch });
    const welcome = await this.next("welcome");
    await this.catchUp();
    return welcome;
  }

  async catchUp() {
    for (;;) {
      const page = await this.next("page");
      if (!page.more) return;
      this.send({ type: "pull", after: page.through });
    }
  }

  /** Sends a push and waits for its whole ack (which may come in several parts). Returns the parts merged. */
  async push(changes: unknown[], options: { seed?: boolean } = {}): Promise<Msg> {
    this.send({ type: "push", changes, ...(options.seed ? { seed: true } : {}) });
    return this.ack();
  }

  async ack(): Promise<Msg> {
    const records: Rec[] = [];
    let parts = 0;
    for (;;) {
      const part = await this.next("ack");
      parts++;
      records.push(...part.records);
      if (!part.more) return { ...part, records, parts };
    }
  }

  /** Waits until a `changes` broadcast arrives (or returns one already queued). */
  changes(timeoutMs?: number): Promise<Msg> {
    return this.next("changes", timeoutMs);
  }

  /** Waits briefly and reports whether any message arrived. For "nothing should be broadcast" checks. */
  async quiet(ms = 150): Promise<boolean> {
    await new Promise((r) => setTimeout(r, ms));
    return this.inbox.length === 0;
  }

  get(kind: string, id: string): Rec | undefined {
    return this.records.get(`${kind}/${id}`);
  }

  /** Live records of one kind, as a plain object keyed by id, for comparing devices. */
  snapshot(): Record<string, unknown> {
    const out: Record<string, unknown> = {};
    for (const [key, r] of [...this.records].sort(([a], [b]) => a.localeCompare(b))) {
      if (!r.deleted) out[key] = r.body;
    }
    return out;
  }

  close() {
    try {
      this.ws.close(1000, "done");
    } catch {
      // Already closed.
    }
  }
}

// ---------------------------------------------------------------------------------------------------------
// Change builders

/** An edit to a record the server already has. */
export function set(kind: string, id: string, fields: Record<string, unknown>, extra: Record<string, unknown> = {}) {
  return { changeId: uid("c"), kind, id, op: "set", fields, ...extra };
}
/** A create (op set with create: true). Also fine for editing a live record. */
export function add(kind: string, id: string, fields: Record<string, unknown>, extra: Record<string, unknown> = {}) {
  return set(kind, id, fields, { create: true, ...extra });
}
export function del(kind: string, id: string, extra: Record<string, unknown> = {}) {
  return { changeId: uid("c"), kind, id, op: "delete", ...extra };
}
export function place(spaceId: string, position: string, section = "pinned", parentId: string | null = null) {
  return { spaceId, section, parentId, position };
}

/** One device with a Space ready, already live. */
export async function deviceWithSpace(name: string, user: string, spaceName = "Home") {
  const device = await Device.connect(name, user);
  await device.sync();
  const spaceId = uid("space");
  const ack = await device.push([add("space", spaceId, { name: spaceName, position: "a0" })]);
  expect(ack.results[0].status).toBe("applied");
  return { device, spaceId };
}
