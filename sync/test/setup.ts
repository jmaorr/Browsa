import { beforeAll } from "vitest";
import { installFetchStub } from "./helpers";

// Answers the JWKS URL with the test key set and stubs the Clerk Backend API. See helpers.ts.
beforeAll(() => installFetchStub());
