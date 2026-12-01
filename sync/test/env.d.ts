// Types for `env` and `exports` from "cloudflare:workers" inside tests.
declare namespace Cloudflare {
  interface Env {
    SYNC: DurableObjectNamespace<import("../src/user-sync").UserSync>;
    CLERK_ISSUER: string;
    CLERK_JWKS_URL: string;
    CLERK_AUTHORIZED_PARTIES: string;
    CLERK_API_URL: string;
    CLERK_SECRET_KEY?: string;
  }
  interface GlobalProps {
    mainModule: typeof import("../src/index");
    durableNamespaces: "UserSync";
  }
}
