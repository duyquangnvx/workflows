#!/usr/bin/env bash
set -euo pipefail
readonly PING_ATTEMPTS=30
readonly PING_INTERVAL_SECONDS=1
for _ in $(seq "$PING_ATTEMPTS"); do
  curl -sf http://localhost:4873/-/ping > /dev/null && break
  sleep "$PING_INTERVAL_SECONDS"
done
token=$(curl -sf -X PUT -H 'content-type: application/json' \
  -d '{"name":"ci","password":"ci-password"}' \
  http://localhost:4873/-/user/org.couchdb.user:ci | jq -er .token)
echo "::add-mask::$token"
# pnpm reads no environment variables in a project .npmrc, so the token goes in ~/.npmrc.
echo "//localhost:4873/:_authToken=$token" >> ~/.npmrc
