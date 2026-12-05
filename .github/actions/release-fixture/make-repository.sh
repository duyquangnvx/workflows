#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$(dirname "$DEST")"
cp -R "$FIXTURE" "$DEST"
origin="$RUNNER_TEMP/origin-$(basename "$DEST").git"
git init -q --bare -b main "$origin"
cd "$DEST"
git init -q -b main
git config user.name ci
git config user.email ci@example.invalid
git add -A
git commit -q -m "chore: fixture"
git remote add origin "$origin"
git push -q origin main
