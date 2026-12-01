/**
 * Clerk session token verification.
 *
 * Runs in the Worker, before any request or WebSocket upgrade reaches a Durable Object. There is no switch that
 * skips it: tests sign their own tokens and answer the JWKS URL with their own key set.
 *
 * Tokens are never logged, in whole or in part. Failures log only jose's error code.
 */

import { createRemoteJWKSet, errors, jwtVerify } from "jose";
import type { Env } from "./env";

/** Clerk tokens last about a minute; a reconnecting client can present one that has only just expired. */
export const CLOCK_TOLERANCE_SECONDS = 5 * 60;

export type AuthResult =
  | { ok: true; userId: string }
  | { ok: false; status: 401 | 403 | 503; reason: string };

let cachedJwks: ReturnType<typeof createRemoteJWKSet> | null = null;
let cachedJwksUrl: string | null = null;

function jwksFor(url: string) {
  if (!cachedJwks || cachedJwksUrl !== url) {
    cachedJwks = createRemoteJWKSet(new URL(url));
    cachedJwksUrl = url;
  }
  return cachedJwks;
}

/** The bearer token from the Authorization header. A token in the URL is deliberately not read. */
export function bearerToken(request: Request): string | null {
  const header = request.headers.get("Authorization");
  if (!header) return null;
  const match = /^Bearer\s+(\S+)$/i.exec(header.trim());
  return match ? match[1] : null;
}

/** jose error codes that mean "this token is not acceptable", as opposed to "we could not check it". */
const TOKEN_FAULTS = new Set([
  "ERR_JWT_EXPIRED",
  "ERR_JWT_CLAIM_VALIDATION_FAILED",
  "ERR_JWT_INVALID",
  "ERR_JWS_INVALID",
  "ERR_JWS_SIGNATURE_VERIFICATION_FAILED",
  "ERR_JWKS_NO_MATCHING_KEY",
  "ERR_JWKS_MULTIPLE_MATCHING_KEYS",
  "ERR_JOSE_ALG_NOT_ALLOWED",
  "ERR_JOSE_NOT_SUPPORTED",
]);

export function authorizedParties(env: Env): string[] {
  return (env.CLERK_AUTHORIZED_PARTIES ?? "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}

/**
 * Verify the request's Clerk session token. Fails closed on any missing configuration.
 * `clockTolerance` defaults to 5 minutes; account deletion passes 0 so an expired token never deletes anything.
 */
export async function authenticate(
  request: Request,
  env: Env,
  options: { clockTolerance?: number } = {},
): Promise<AuthResult> {
  const token = bearerToken(request);
  if (!token) return { ok: false, status: 401, reason: "Missing bearer token" };

  if (!env.CLERK_JWKS_URL || !env.CLERK_ISSUER) {
    console.error("[auth] CLERK_JWKS_URL or CLERK_ISSUER is not configured");
    return { ok: false, status: 503, reason: "Authentication is not configured" };
  }

  let payload;
  try {
    ({ payload } = await jwtVerify(token, jwksFor(env.CLERK_JWKS_URL), {
      issuer: env.CLERK_ISSUER,
      clockTolerance: options.clockTolerance ?? CLOCK_TOLERANCE_SECONDS,
      algorithms: ["RS256"],
      requiredClaims: ["sub", "exp"],
    }));
  } catch (error) {
    const code = error instanceof errors.JOSEError ? error.code : "non-jose";
    if (TOKEN_FAULTS.has(code)) {
      console.warn(`[auth] token refused: ${code}`);
      return { ok: false, status: 401, reason: "Invalid or expired token" };
    }
    // Could not fetch or read Clerk's key set. Not the client's fault; it should retry, not sign out.
    console.error(`[auth] could not verify token: ${code}`);
    return { ok: false, status: 503, reason: "Could not verify token, try again" };
  }

  const sub = payload.sub;
  if (typeof sub !== "string" || sub.length === 0 || sub.length > 200) {
    return { ok: false, status: 401, reason: "Token has no usable subject" };
  }

  // Clerk sets `azp` from the Origin of the request that minted the token; native SDKs may send none. As in
  // Clerk's own verifier, a missing `azp` passes and a present one must be listed.
  const azp = payload.azp;
  if (azp !== undefined) {
    if (typeof azp !== "string" || !authorizedParties(env).includes(azp)) {
      console.warn("[auth] token refused: unauthorised party");
      return { ok: false, status: 403, reason: "Token is not for this service" };
    }
  }

  return { ok: true, userId: sub };
}
