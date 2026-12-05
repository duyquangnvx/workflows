#!/usr/bin/env bash
set -euo pipefail
dir="$RUNNER_TEMP/check-package"
rm -rf "$dir"
mkdir -p "$dir/packs"
{
  echo "report=$dir/report.md"
  echo "packs=$dir/packs"
} >> "$GITHUB_OUTPUT"
