/**
 * UserSync: one Durable Object per user, named by the Clerk user id.
 *
 * Built on PartyServer with hibernating WebSockets, so an idle connection costs nothing. The Worker (index.ts)
 * has already verified the token and chosen this object from the token's `sub` before any request arrives here;
 * nothing in this class reads a user id from the request.
 *
 * Per-connection state (kept in the WebSocket attachment, so it survives hibernation):
 *   expiresAt   when the socket must be closed (60 minutes after it opened)
 *   hello       whether `hello` has been received
 *   live        whether catch-up has finished; only live connections push and get `changes` broadcasts
 *   tokens, at  the change rate limiter (a token bucket, one token per change)
 *
 * One alarm serves three jobs: closing sockets at their maximum life, the daily prune of old tombstones, and,
 * after account deletion, retrying the deletion of the Clerk user until it succeeds.
 */

import { type Connection, type ConnectionContext, Server, type WSMessage } from "partyserver";
import type { Env } from "./env";
import {
  CLOSE,
  DAY_MS,
  LIMITS,
  MAX_SOCKET_MS,
  PROTOCOL_VERSION,
  PUSH_RATE,
  QUOTAS,
  type ChangeResult,
  type PushRate,
  type Quotas,
  type WireRecord,
} from "./protocol";
import { type Collector, Store, chunkRecords } from "./store";

type ConnState = { expiresAt: number; hello: boolean; live: boolean; tokens: number; at: number };

const encoder = new TextEncoder();

/** Deletes a Clerk user through the Backend API. A 404 means already gone, which counts as done. */
export async function deleteClerkUser(env: Env, userId: string): Promise<boolean> {
  if (!env.CLERK_SECRET_KEY || !env.CLERK_API_URL) return false;
  try {
    const url = `${env.CLERK_API_URL.replace(/\/+$/, "")}/v1/users/${encodeURIComponent(userId)}`;
    const response = await fetch(url, { method: "DELETE", headers: { Authorization: `Bearer ${env.CLERK_SECRET_KEY}` } });
    if (response.ok || response.status === 404) return true;
    console.error(`[account] Clerk refused user deletion: HTTP ${response.status}`);
    return false;
  } catch (error) {
    console.error("[account] could not reach Clerk:", error instanceof Error ? error.message : "unknown");
    return false;
  }
}

/** The production Clerk issuer. TEST_LIMITS never applies under it. */
const PRODUCTION_ISSUER = "https://clerk.browsa.app";

/**
 * Lower limits for a local test run, from the TEST_LIMITS var (JSON shaped like `{ pushRate, quotas }`).
 * Returns null, and nothing changes, unless TEST_LIMITS is set and the issuer is not the production one. Each
 * value can only lower its default (a larger, missing, negative or non-number value keeps the default), so even
 * if it were set in the wrong place it could not weaken a limit.
 */
export function testLimits(env: Pick<Env, "CLERK_ISSUER" | "TEST_LIMITS">): { pushRate: PushRate; quotas: Quotas } | null {
  if (!env.TEST_LIMITS || env.CLERK_ISSUER === PRODUCTION_ISSUER) return null;
  let raw: { pushRate?: Record<string, unknown>; quotas?: Record<string, unknown> };
  try {
    raw = JSON.parse(env.TEST_LIMITS);
    if (typeof raw !== "object" || raw === null) return null;
  } catch {
    return null;
  }
  const lower = (base: number, value: unknown) => (typeof value === "number" && value >= 0 && value < base ? value : base);
  const pushRate = {
    capacity: lower(PUSH_RATE.capacity, raw.pushRate?.capacity),
    refillPerSecond: lower(PUSH_RATE.refillPerSecond, raw.pushRate?.refillPerSecond),
  };
  const q = raw.quotas ?? {};
  const records: Record<string, number> = {};
  for (const [kind, cap] of Object.entries(QUOTAS.records)) {
    records[kind] = lower(cap, (q.records as Record<string, unknown> | undefined)?.[kind]);
  }
  const quotas: Quotas = {
    records,
    historyRows: lower(QUOTAS.historyRows, q.historyRows),
    markers: lower(QUOTAS.markers, q.markers),
    databaseBytes: lower(QUOTAS.databaseBytes, q.databaseBytes),
    appliedChanges: lower(QUOTAS.appliedChanges, q.appliedChanges),
    sockets: lower(QUOTAS.sockets, q.sockets),
  };
  return { pushRate, quotas };
}

export class UserSync extends Server<Env> {
  static options = { hibernate: true };

  readonly store: Store;
  /** Push rate per socket. Tests lower it on one object to exercise it. */
  pushRate: PushRate = { ...PUSH_RATE };

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.store = new Store(ctx.storage);
    this.store.init();
    const lowered = testLimits(env);
    if (lowered) {
      this.pushRate = lowered.pushRate;
      this.store.quotas = lowered.quotas;
    }
    // Answered by the runtime without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  /**
   * Refuse deleted accounts at the handshake, before PartyServer accepts a socket. At the per-user socket cap,
   * close the oldest socket (it is most likely dead: a phone that lost its network) and accept the new one.
   */
  async fetch(request: Request): Promise<Response> {
    if (this.store.isDeleted()) return new Response("Account deleted", { status: 410 });
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("Not found", { status: 404 });
    const open = [...this.getConnections<ConnState>()].sort((a, b) => (a.state?.expiresAt ?? 0) - (b.state?.expiresAt ?? 0));
    for (let i = 0; i <= open.length - this.store.quotas.sockets; i++) {
      try {
        open[i].close(CLOSE.replaced, "Replaced by a newer connection");
      } catch {
        // Already closing.
      }
    }
    return super.fetch(request);
  }

  async onConnect(connection: Connection<ConnState>, _ctx: ConnectionContext) {
    const now = Date.now();
    const expiresAt = now + MAX_SOCKET_MS;
    connection.setState({ expiresAt, hello: false, live: false, tokens: this.pushRate.capacity, at: now });
    await this.scheduleAlarm(expiresAt);
  }

  async onMessage(connection: Connection<ConnState>, message: WSMessage) {
    try {
      await this.handle(connection, message);
    } catch (error) {
      console.error("[sync] message failed:", error instanceof Error ? error.message : "unknown");
      this.closeWithError(connection);
    }
  }

  private closeWithError(connection: Connection) {
    try {
      this.send(connection, { type: "error", code: "internal", message: "Server error." });
      connection.close(CLOSE.internal, "Server error");
    } catch {
      // Already closing.
    }
  }

  private send(connection: Connection, message: unknown) {
    connection.send(JSON.stringify(message));
  }

  private error(connection: Connection, code: string, message: string, extra: Record<string, unknown> = {}) {
    this.send(connection, { type: "error", code, message, ...extra });
  }

  private async handle(connection: Connection<ConnState>, message: WSMessage) {
    if (this.store.isDeleted()) {
      this.error(connection, "account_deleted", "This account was deleted.");
      connection.close(CLOSE.accountDeleted, "Account deleted");
      return;
    }
    const state = connection.state;
    if (!state || Date.now() >= state.expiresAt) {
      connection.close(CLOSE.maxLife, "Socket reached its maximum life");
      return;
    }
    if (typeof message !== "string") return this.error(connection, "bad_message", "Send JSON text frames.");
    if (message.length > LIMITS.maxFrameBytes || encoder.encode(message).byteLength > LIMITS.maxFrameBytes) {
      return this.error(connection, "too_large", "Frame is over 4 MiB.");
    }

    let msg: Record<string, unknown>;
    try {
      const parsed = JSON.parse(message);
      if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) throw new Error();
      msg = parsed;
    } catch {
      return this.error(connection, "bad_message", "Not a JSON object.");
    }

    if (msg.type !== "hello" && !state.hello) return this.error(connection, "hello_required", "Send hello first.");

    switch (msg.type) {
      case "hello":
        return this.onHello(connection, state, msg);
      case "pull": {
        if (state.live) return this.error(connection, "already_live", "Catch-up has finished; changes arrive by themselves.");
        const after = msg.after;
        if (typeof after !== "number" || !Number.isInteger(after) || after < 0) {
          return this.error(connection, "bad_message", "pull needs a whole-number after.");
        }
        return this.sendPage(connection, after, false);
      }
      case "push":
        if (!state.live) return this.error(connection, "not_live", "Finish catching up before pushing.");
        return this.onPush(connection, state, msg);
      default:
        return this.error(connection, "bad_message", "Unknown message type.");
    }
  }

  private onHello(connection: Connection<ConnState>, state: ConnState, msg: Record<string, unknown>) {
    if (state.hello) return this.error(connection, "bad_message", "hello was already sent.");
    if (msg.protocol !== PROTOCOL_VERSION) {
      this.error(connection, "unsupported_protocol", `This server speaks protocol ${PROTOCOL_VERSION}.`);
      connection.close(CLOSE.unsupportedProtocol, "Unsupported protocol");
      return;
    }
    const lastSeq = msg.lastSeq ?? 0;
    if (typeof lastSeq !== "number" || !Number.isInteger(lastSeq) || lastSeq < 0) {
      return this.error(connection, "bad_message", "lastSeq must be a whole number.");
    }
    const epoch = typeof msg.epoch === "string" ? msg.epoch : null;

    const store = this.store;
    let resync: string | null = null;
    if (lastSeq > 0) {
      if (epoch !== null && epoch !== store.epoch) resync = "epoch_changed";
      else if (lastSeq > store.seq) resync = "ahead_of_server";
      else if (lastSeq < store.horizon) resync = "too_far_behind";
    }

    connection.setState({ ...state, hello: true });
    this.send(connection, {
      type: "welcome",
      protocol: PROTOCOL_VERSION,
      epoch: store.epoch,
      seq: store.seq,
      resync,
      maxSocketSeconds: MAX_SOCKET_MS / 1000,
      limits: {
        maxFrameBytes: LIMITS.maxFrameBytes,
        maxChanges: LIMITS.maxChanges,
        maxSeedChanges: LIMITS.maxSeedChanges,
        maxHistoryEntries: LIMITS.maxHistoryEntries,
        maxBodyBytes: LIMITS.maxBodyBytes,
        pageRecords: LIMITS.pageRecords,
        pageBytes: LIMITS.pageBytes,
      },
    });
    this.sendPage(connection, resync ? 0 : lastSeq, false);
  }

  /** Sends one catch-up page; the connection goes live after the last one. */
  private sendPage(connection: Connection<ConnState>, after: number, reset: boolean) {
    const page = this.store.page(after);
    this.send(connection, { type: "page", records: page.records, through: page.through, more: page.more, ...(reset ? { reset: true } : {}) });
    const state = connection.state!;
    if (state.live !== !page.more) connection.setState({ ...state, live: !page.more });
  }

  /**
   * Takes `cost` tokens (capped at the bucket size) from the socket's bucket. Returns 0, or the wait in ms
   * before the push could be covered.
   */
  private takeTokens(connection: Connection<ConnState>, state: ConnState, cost: number, now: number): number {
    const { capacity, refillPerSecond } = this.pushRate;
    const needed = Math.min(cost, capacity);
    const tokens = Math.min(capacity, state.tokens + ((now - state.at) / 1000) * refillPerSecond);
    if (tokens < needed) {
      connection.setState({ ...state, tokens, at: now });
      return Math.ceil(((needed - tokens) / refillPerSecond) * 1000);
    }
    connection.setState({ ...state, tokens: tokens - needed, at: now });
    return 0;
  }

  private async onPush(connection: Connection<ConnState>, state: ConnState, msg: Record<string, unknown>) {
    const changes = msg.changes;
    const seed = msg.seed === true;
    if (!Array.isArray(changes)) return this.error(connection, "bad_message", "push needs a changes array.");
    if (changes.length > (seed ? LIMITS.maxSeedChanges : LIMITS.maxChanges)) {
      return this.error(connection, "too_large", "Too many changes in one push.");
    }
    const now = Date.now();
    // One token per change, one per entry for a history batch. The seed that fills an empty account is free;
    // after it the account is not empty, so that can happen only once.
    const cost =
      seed && this.store.isEmpty()
        ? 0
        : changes.reduce((sum: number, c: unknown) => {
            const entries = (c as { entries?: unknown })?.entries;
            return sum + (Array.isArray(entries) ? Math.max(1, entries.length) : 1);
          }, 0);
    const wait = this.takeTokens(connection, state, cost, now);
    if (wait > 0) return this.error(connection, "rate_limited", "Too many changes; wait and send again.", { retryAfterMs: wait });

    let results: ChangeResult[] = [];
    let out: Collector | null = null;
    let failure: unknown = null;
    let seedRefused = false;
    try {
      if (seed) {
        const applied = this.store.applySeed(changes, now);
        ({ results, out } = applied);
        seedRefused = !applied.accepted && results.some((r) => r.reason === "not_empty");
      } else {
        const applied = this.store.applyPush(changes, now);
        ({ results, out } = applied);
        failure = applied.failure ?? null;
      }
      // The ack, in parts if it is large. Records first, results with the last part.
      const parts = chunkRecords(out.all());
      if (parts.length === 0) parts.push([]);
      parts.forEach((records, i) => {
        const last = i === parts.length - 1;
        this.send(connection, { type: "ack", records, results: last ? results : [], more: !last });
      });
    } catch (error) {
      failure ??= error;
    } finally {
      // Whatever happened above, every committed change reaches the other live devices, so none of them moves
      // past a seq it never received. A connection that cannot take it is closed and will catch up.
      const written = out?.writtenRecords() ?? [];
      if (written.length) this.broadcastChanges(written, connection.id);
    }

    if (failure) {
      console.error("[sync] push failed part-way:", failure instanceof Error ? failure.message : "unknown");
      // The sender reconnects, catches up and resends what has no result; change ids make that safe.
      this.closeWithError(connection);
      return;
    }

    if (out && out.written.size) {
      if (this.store.nextPrune === null) this.store.nextPrune = now + DAY_MS;
      await this.scheduleAlarm(this.store.nextPrune!);
    }

    // The account was not empty: hand this device the current state so it can run first join against it.
    if (seedRefused) {
      connection.setState({ ...connection.state!, live: false });
      this.sendPage(connection, 0, true);
    }
  }

  private broadcastChanges(records: WireRecord[], exceptId: string) {
    const messages = chunkRecords(records).map((chunk) => JSON.stringify({ type: "changes", records: chunk }));
    for (const connection of this.getConnections<ConnState>()) {
      if (connection.id === exceptId || !connection.state?.live) continue;
      try {
        for (const message of messages) connection.send(message);
      } catch {
        // It missed some seqs: close it so it reconnects and catches up from its lastSeq.
        try {
          connection.close(CLOSE.internal, "Missed changes");
        } catch {
          // Already closed.
        }
      }
    }
  }

  // ---------------------------------------------------------------------------------------------------------
  // Alarm: socket life, pruning, Clerk deletion retries

  private async scheduleAlarm(at: number) {
    const current = await this.ctx.storage.getAlarm();
    if (current === null || current > at) await this.ctx.storage.setAlarm(at);
  }

  /** Closes sockets past their maximum life. Returns how many were closed. */
  closeExpired(now: number): number {
    let closed = 0;
    for (const connection of this.getConnections<ConnState>()) {
      const expiresAt = connection.state?.expiresAt ?? 0;
      if (expiresAt <= now) {
        try {
          connection.close(CLOSE.maxLife, "Socket reached its maximum life");
        } catch {
          // Already closing.
        }
        closed++;
      }
    }
    return closed;
  }

  async onAlarm() {
    const now = Date.now();
    const deletion = this.store.deletion();
    if (deletion) {
      if (deletion.clerk_deleted_at === null) {
        const next = this.store.recordClerkAttempt(await deleteClerkUser(this.env, deletion.user_id), now);
        if (next !== null) await this.ctx.storage.setAlarm(next);
      }
      return;
    }

    this.closeExpired(now);
    const nextPrune = this.store.nextPrune;
    if (nextPrune !== null && now >= nextPrune) {
      this.store.prune(now);
      this.store.nextPrune = now + DAY_MS;
    }

    let next = this.store.nextPrune ?? Infinity;
    for (const connection of this.getConnections<ConnState>()) {
      const expiresAt = connection.state?.expiresAt;
      if (expiresAt !== undefined && expiresAt > now) next = Math.min(next, expiresAt);
    }
    if (Number.isFinite(next)) await this.ctx.storage.setAlarm(next);
  }

  // ---------------------------------------------------------------------------------------------------------
  // Account deletion (RPC from the Worker)

  /**
   * Marks the account deleted for good, removes all its data, closes every socket with 4003, then deletes the
   * Clerk user. If that fails, the alarm keeps retrying with backoff until it succeeds. Safe to call again.
   * From now on `fetch` answers 410 and any message on a socket still open is refused.
   */
  async deleteAccount(): Promise<{ dataDeleted: true; clerkDeleted: boolean }> {
    const now = Date.now();
    this.store.markDeletedAndWipe(now, this.name);
    for (const connection of this.getConnections()) {
      try {
        connection.send(JSON.stringify({ type: "error", code: "account_deleted", message: "This account was deleted." }));
        connection.close(CLOSE.accountDeleted, "Account deleted");
      } catch {
        // Already closing.
      }
    }

    const deletion = this.store.deletion()!;
    if (deletion.clerk_deleted_at !== null) return { dataDeleted: true, clerkDeleted: true };
    const ok = await deleteClerkUser(this.env, deletion.user_id);
    const next = this.store.recordClerkAttempt(ok, Date.now());
    if (next === null) await this.ctx.storage.deleteAlarm();
    else await this.ctx.storage.setAlarm(next);
    return { dataDeleted: true, clerkDeleted: ok };
  }
}
