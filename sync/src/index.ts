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

function text(body: string, status: number): Response {
  return new Response(body, { status, headers: { "Content-Type": "text/plain; charset=utf-8" } });
}

async function handleSync(request: Request, env: Env): Promise<Response> {
  if (request.method !== "GET") return text("Method not allowed", 405);
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return text("Expected a WebSocket upgrade", 426);

  const auth = await authenticate(request, env);
  if (!auth.ok) return text(auth.reason, auth.status);

  // Hand the Durable Object a clean request: a fixed URL (no query string, so nothing client-chosen such as
  // PartyServer's `_pk` connection id gets through) and no Authorization header.
  const headers = new Headers(request.headers);
  headers.delete("Authorization");
  const forwarded = new Request("https://user-sync.internal/v1/sync", { method: "GET", headers });
  return env.SYNC.getByName(auth.userId).fetch(forwarded);
}

async function handleDeleteAccount(request: Request, env: Env): Promise<Response> {
  const auth = await authenticate(request, env);
  if (!auth.ok) return text(auth.reason, auth.status);

  if (!env.CLERK_SECRET_KEY || !env.CLERK_API_URL) {
    console.error("[account] CLERK_SECRET_KEY or CLERK_API_URL is not configured");
    return Response.json({ deleted: false, step: "config", dataDeleted: false }, { status: 503 });
  }

  try {
    const stub = await getServerByName(env.SYNC, auth.userId);
    await stub.deleteAccount();
  } catch (error) {
    console.error("[account] wiping stored data failed:", error instanceof Error ? error.message : "unknown");
    return Response.json({ deleted: false, step: "data", dataDeleted: false }, { status: 500 });
  }

  // Clerk Backend API: DELETE /v1/users/{user_id}. A 404 means the user is already gone, which is the goal.
  try {
    const url = `${env.CLERK_API_URL.replace(/\/+$/, "")}/v1/users/${encodeURIComponent(auth.userId)}`;
    const response = await fetch(url, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${env.CLERK_SECRET_KEY}` },
    });
    if (!response.ok && response.status !== 404) {
      console.error(`[account] Clerk refused user deletion: HTTP ${response.status}`);
      return Response.json({ deleted: false, step: "clerk", dataDeleted: true }, { status: 502 });
    }
  } catch (error) {
    console.error("[account] could not reach Clerk:", error instanceof Error ? error.message : "unknown");
    return Response.json({ deleted: false, step: "clerk", dataDeleted: true }, { status: 502 });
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
