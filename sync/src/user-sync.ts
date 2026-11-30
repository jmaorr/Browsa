/**
 * UserSync: one Durable Object per user, named by the Clerk user id.
 *
 * Built on PartyServer with hibernating WebSockets, so an idle connection costs nothing. The Worker (index.ts)
 * has already verified the token and chosen this object from the token's `sub` before any request arrives here;
 * nothing in this class reads a user id from the request.
 *
 * Per-connection state (kept in the WebSocket attachment, so it survives hibernation):
 *   expiresAt  when the socket must be closed (60 minutes after it opened)
 *   hello      whether `hello` has been received
 *   live       whether catch-up has finished; only live connections get `changes` broadcasts
 *
 * One alarm serves two jobs: closing sockets at their maximum life and the daily prune of old tombstones.
 */

import { type Connection, type ConnectionContext, Server, type WSMessage } from "partyserver";
import type { Env } from "./env";
import { CLOSE, DAY_MS, LIMITS, MAX_SOCKET_MS, PROTOCOL_VERSION, type WireRecord } from "./protocol";
import { Store } from "./store";

type ConnState = { expiresAt: number; hello: boolean; live: boolean };

const encoder = new TextEncoder();

export class UserSync extends Server<Env> {
  static options = { hibernate: true };

  readonly store: Store;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.store = new Store(ctx.storage);
    this.store.init();
    // Answered by the runtime without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  /** Refuse every connection to a deleted account at the handshake, before PartyServer accepts a socket. */
  async fetch(request: Request): Promise<Response> {
    if (this.store.isDeleted()) return new Response("Account deleted", { status: 410 });
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("Not found", { status: 404 });
    return super.fetch(request);
  }

  async onConnect(connection: Connection<ConnState>, _ctx: ConnectionContext) {
    const expiresAt = Date.now() + MAX_SOCKET_MS;
    connection.setState({ expiresAt, hello: false, live: false });
    await this.scheduleAlarm(expiresAt);
  }

  async onMessage(connection: Connection<ConnState>, message: WSMessage) {
    try {
      await this.handle(connection, message);
    } catch (error) {
      console.error("[sync] message failed:", error instanceof Error ? error.message : "unknown");
      this.send(connection, { type: "error", code: "internal", message: "Server error." });
      connection.close(CLOSE.internal, "Server error");
    }
  }

  private send(connection: Connection, message: unknown) {
    connection.send(JSON.stringify(message));
  }

  private error(connection: Connection, code: string, message: string) {
    this.send(connection, { type: "error", code, message });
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
        return this.onPush(connection, msg);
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

  private async onPush(connection: Connection<ConnState>, msg: Record<string, unknown>) {
    const changes = msg.changes;
    const seed = msg.seed === true;
    if (!Array.isArray(changes)) return this.error(connection, "bad_message", "push needs a changes array.");
    if (changes.length > (seed ? LIMITS.maxSeedChanges : LIMITS.maxChanges)) {
      return this.error(connection, "too_large", "Too many changes in one push.");
    }

    const now = Date.now();
    let results;
    let out;
    let seedRefused = false;
    if (seed) {
      const applied = this.store.applySeed(changes, now);
      ({ results, out } = applied);
      seedRefused = !applied.accepted && results.some((r) => r.reason === "not_empty");
    } else {
      ({ results, out } = this.store.applyPush(changes, now));
    }

    this.send(connection, { type: "ack", results, records: out.all() });
    const written = out.writtenRecords();
    if (written.length) {
      this.broadcastChanges(written, connection.id);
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
    const message = JSON.stringify({ type: "changes", records });
    for (const connection of this.getConnections<ConnState>()) {
      if (connection.id === exceptId || !connection.state?.live) continue;
      try {
        connection.send(message);
      } catch {
        // A socket that is closing; it will catch up when it reconnects.
      }
    }
  }

  // ---------------------------------------------------------------------------------------------------------
  // Alarm: socket life and pruning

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
    if (this.store.isDeleted()) return;
    const now = Date.now();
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
   * Marks the account deleted for good, removes all its data, and closes every socket with 4003. Safe to call
   * again. From now on `fetch` answers 410 and any message on a socket still open is refused.
   */
  async deleteAccount(): Promise<{ wiped: true }> {
    this.store.markDeletedAndWipe(Date.now());
    await this.ctx.storage.deleteAlarm();
    for (const connection of this.getConnections()) {
      try {
        connection.send(JSON.stringify({ type: "error", code: "account_deleted", message: "This account was deleted." }));
        connection.close(CLOSE.accountDeleted, "Account deleted");
      } catch {
        // Already closing.
      }
    }
    return { wiped: true };
  }
}
