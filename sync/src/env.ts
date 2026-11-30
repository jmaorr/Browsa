import type { UserSync } from "./user-sync";

/** Bindings and configuration. See wrangler.jsonc and README.md. */
export interface Env {
  SYNC: DurableObjectNamespace<UserSync>;
  /** Pinned issuer, e.g. https://clerk.browsa.app. Tokens from any other issuer are refused. */
  CLERK_ISSUER: string;
  /** Clerk's published key set for that issuer. */
  CLERK_JWKS_URL: string;
  /** Comma-separated. Checked only when a token carries `azp`. */
  CLERK_AUTHORIZED_PARTIES: string;
  /** Clerk Backend API base, normally https://api.clerk.com. */
  CLERK_API_URL: string;
  /** Secret. Used only to delete the Clerk user on account deletion. */
  CLERK_SECRET_KEY?: string;
}
