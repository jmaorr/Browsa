/**
 * The browsa-sync Worker.
 *
 *   GET    /v1/health    no auth
 *   GET    /v1/sync      WebSocket upgrade, Clerk token in the Authorization header
 *   DELETE /v1/account   delete the user's data, then the Clerk user
 *
 * The token is verified here, before anything reaches a Durable Object, and the object is chosen only from the
 * verified `sub`. Nothing in the URL names a user or a room, so PartyServer's URL routing is not used. A failed
 * check fails the HTTP request (and so the WebSocket handshake) itself.
 */

import { getServerByName } from "partyserver";
import { authenticate } from "./auth";
import type { Env } from "./env";
import { UserSync } from "./user-sync";

export { UserSync };
export type { Env };

const FORWARDED_HEADERS = [
  "Upgrade",
  "Connection",
  "Sec-WebSocket-Key",
  "Sec-WebSocket-Version",
  "Sec-WebSocket-Extensions",
  "Sec-WebSocket-Protocol",
];

function text(body: string, status: number): Response {
  return new Response(body, { status, headers: { "Content-Type": "text/plain; charset=utf-8" } });
}

/**
 * The request handed to the Durable Object: a fixed URL (no query string, so nothing client-chosen such as
 * PartyServer's `_pk` connection id gets through) and only the headers a WebSocket upgrade needs. In particular
 * `x-partykit-props`, `x-partykit-room` and the Authorization header never reach it.
 */
export function forwardedRequest(request: Request): Request {
  const headers = new Headers();
  for (const name of FORWARDED_HEADERS) {
    const value = request.headers.get(name);
    if (value !== null) headers.set(name, value);
  }
  return new Request("https://user-sync.internal/v1/sync", { method: "GET", headers });
}

async function handleSync(request: Request, env: Env): Promise<Response> {
  if (request.method !== "GET") return text("Method not allowed", 405);
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return text("Expected a WebSocket upgrade", 426);

  const auth = await authenticate(request, env);
  if (!auth.ok) return text(auth.reason, auth.status);

  const forwarded = forwardedRequest(request);
  return env.SYNC.getByName(auth.userId).fetch(forwarded);
}

async function handleDeleteAccount(request: Request, env: Env): Promise<Response> {
  // No clock tolerance here: deleting an account needs a token that has not expired.
  const auth = await authenticate(request, env, { clockTolerance: 0 });
  if (!auth.ok) return text(auth.reason, auth.status);

  if (!env.CLERK_SECRET_KEY || !env.CLERK_API_URL) {
    console.error("[account] CLERK_SECRET_KEY or CLERK_API_URL is not configured");
    return Response.json({ deleted: false, step: "config", dataDeleted: false }, { status: 503 });
  }

  let result;
  try {
    const stub = await getServerByName(env.SYNC, auth.userId);
    result = await stub.deleteAccount();
  } catch (error) {
    console.error("[account] wiping stored data failed:", error instanceof Error ? error.message : "unknown");
    return Response.json({ deleted: false, step: "data", dataDeleted: false }, { status: 500 });
  }

  // The data is gone either way. If Clerk refused, the object keeps retrying from its alarm.
  if (!result.clerkDeleted) {
    return Response.json({ deleted: false, step: "clerk", dataDeleted: true, retrying: true }, { status: 502 });
  }
  return Response.json({ deleted: true });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const { pathname } = new URL(request.url);
    if (pathname === "/v1/health" && request.method === "GET") return Response.json({ ok: true });
    if (pathname === "/v1/sync") return handleSync(request, env);
    if (pathname === "/v1/account") {
      if (request.method !== "DELETE") return text("Method not allowed", 405);
      return handleDeleteAccount(request, env);
    }
    return text("Not found", 404);
  },
} satisfies ExportedHandler<Env>;
