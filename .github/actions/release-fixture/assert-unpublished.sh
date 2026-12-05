#!/usr/bin/env bash
set -euo pipefail
for pkg in $PACKAGES; do
  status=$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:4873/${pkg/\//%2f}")
  if [[ "$status" != 404 ]]; then
    echo "::error::Verdaccio answers $status for $pkg, expected 404: the name may exist on npmjs.org, which Verdaccio proxies"
    exit 1
  fi
done
