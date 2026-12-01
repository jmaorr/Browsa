#!/bin/zsh
# End-to-end test of the Swift sync client against the real server code (sync/) under `wrangler dev`.
#
# Nothing is deployed and no Cloudflare resources are made: wrangler runs the Worker locally, with its Durable
# Object storage in this worktree's .build/. Clerk is replaced by a throwaway key: keys.mjs serves its public half
# as the JWKS on a local port, the Worker is pointed at it with --var (its production code is unchanged), and the
# Swift test signs tokens with the private half. The same local server stands in for Clerk's Backend API, so
# account deletion can run (it answers every request with 200). Needs `npm ci` to have been run in sync/.
#
# Usage, from anywhere: Packages/BrowserKit/Tests/SyncE2E/run.sh
set -u
here=${0:A:h}
root=$(git -C "$here" rev-parse --show-toplevel)
work="$root/.build/sync-e2e"
mkdir -p "$work"
jwks_port=${SYNC_E2E_JWKS_PORT:-18788}
port=${SYNC_E2E_PORT:-18787}
issuer="https://clerk.e2e.test"

node "$here/keys.mjs" "$work" "$jwks_port" > "$work/keys.log" 2>&1 &
keys_pid=$!
(cd "$root/sync" && exec npx wrangler dev --ip 127.0.0.1 --port "$port" --inspector-port $((port + 10)) --persist-to "$work/state" \
    --var "CLERK_ISSUER:$issuer" --var "CLERK_JWKS_URL:http://127.0.0.1:$jwks_port/jwks.json" \
    --var "CLERK_API_URL:http://127.0.0.1:$jwks_port" --var "CLERK_SECRET_KEY:sk_test_e2e_not_a_real_key" \
    --log-level warn > "$work/wrangler.log" 2>&1) &
wrangler_pid=$!
# A second server with lowered limits (TEST_LIMITS, honoured only off the production issuer) for the quota and
# rate tests, so they don't slow or upset the others.
limited_port=${SYNC_E2E_LIMITED_PORT:-18789}
limits='{"pushRate":{"capacity":20,"refillPerSecond":40},"quotas":{"records":{"tab":30}}}'
(cd "$root/sync" && exec npx wrangler dev --ip 127.0.0.1 --port "$limited_port" --inspector-port $((limited_port + 10)) --persist-to "$work/state-limited" \
    --var "CLERK_ISSUER:$issuer" --var "CLERK_JWKS_URL:http://127.0.0.1:$jwks_port/jwks.json" \
    --var "TEST_LIMITS:$limits" --log-level warn > "$work/wrangler-limited.log" 2>&1) &
limited_pid=$!

cleanup() {
  kill $wrangler_pid $limited_pid $keys_pid 2>/dev/null
  pkill -P $wrangler_pid 2>/dev/null
  pkill -P $limited_pid 2>/dev/null
  pkill -f "workerd.*$limited_port" 2>/dev/null
  # workerd is started by wrangler; stop the one on our port.
  pkill -f "workerd.*$port" 2>/dev/null
  wait 2>/dev/null
}
trap cleanup EXIT INT TERM

for i in {1..120}; do
  curl -sf "http://127.0.0.1:$port/v1/health" > /dev/null && break
  sleep 0.5
done
for i in {1..120}; do
  curl -sf "http://127.0.0.1:$limited_port/v1/health" > /dev/null && break
  sleep 0.5
done
if ! curl -sf "http://127.0.0.1:$port/v1/health" > /dev/null || ! curl -sf "http://127.0.0.1:$limited_port/v1/health" > /dev/null; then
  echo "The server didn't start; see $work/wrangler.log"
  exit 1
fi

cd "$root/Packages/BrowserKit"
SYNC_E2E_LIMITED_URL="ws://127.0.0.1:$limited_port/v1/sync" SYNC_E2E_HTTP="http://127.0.0.1:$port" SYNC_E2E_URL="ws://127.0.0.1:$port/v1/sync" SYNC_E2E_KEY="$work/key.pem" SYNC_E2E_ISSUER="$issuer" \
  swift test --filter SyncE2ETests
