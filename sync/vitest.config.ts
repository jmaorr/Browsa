import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

// Tests run inside workerd. The Clerk settings below point at hosts that do not exist: tests answer the JWKS
// URL with a key set they generate (see test/helpers.ts), and stub the Clerk Backend API the same way.
export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: "./wrangler.jsonc" },
      miniflare: {
        bindings: {
          CLERK_ISSUER: "https://clerk.browsa.test",
          CLERK_JWKS_URL: "https://clerk.browsa.test/.well-known/jwks.json",
          CLERK_AUTHORIZED_PARTIES: "https://browsa.test,app.browsa.test",
          CLERK_API_URL: "https://api.clerk.test",
          CLERK_SECRET_KEY: "sk_test_not_a_real_key",
        },
      },
    }),
  ],
  test: {
    setupFiles: ["./test/setup.ts"],
  },
});
