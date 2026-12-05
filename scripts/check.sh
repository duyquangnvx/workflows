#!/usr/bin/env bash
set -uo pipefail

readonly ACTIONLINT_IMAGE="rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667"
readonly YQ_IMAGE="mikefarah/yq:4.54.3@sha256:7834187596ad56fd5a81436114e0b0b9dd54c91bb43946d1f7145b2be5f9c3d2"
readonly ZIZMOR_IMAGE="ghcr.io/zizmorcore/zizmor:1.33.1@sha256:ecd3ffe6158de1322e05a044ed43749bee12b1dccb7e1a7859bc6ac4b2a1c516"

cd "$(dirname "$0")/.." || exit 1
repo=$(pwd -W 2> /dev/null || pwd)
failed=()

# Git Bash on Windows rewrites /repo into a Windows path unless told not to.
in_docker() {
  local entrypoint=()
  if [[ "$1" == --entrypoint=* ]]; then
    entrypoint=("$1")
    shift
  fi
  local image=$1
  shift
  MSYS_NO_PATHCONV=1 docker run --rm -v "$repo:/repo" -w /repo "${entrypoint[@]}" "$image" "$@"
}

run_check() {
  local name=$1
  shift
  echo "== $name"
  if "$@"; then
    echo "-- $name: passed"
  else
    echo "-- $name: failed"
    failed+=("$name")
  fi
}

actionlint() {
  in_docker "$ACTIONLINT_IMAGE" -no-color
}

shellcheck() {
  local scripts
  mapfile -t scripts < <(git ls-files --cached --others --exclude-standard '*.sh')
  in_docker --entrypoint=shellcheck "$ACTIONLINT_IMAGE" "${scripts[@]}"
}

composite_runs() {
  local actions offenders
  mapfile -t actions < <(git ls-files --cached --others --exclude-standard '.github/actions/*/action.yml')
  offenders=$(in_docker "$YQ_IMAGE" -e=false \
    '.runs.steps[] | select(has("run") and (.run | sub("\n$"; "") | test("\n"))) | filename + ": step " + (.name // .run)' \
    "${actions[@]}") || return 1
  [[ -z "$offenders" ]] && return 0
  printf '%s\n' "$offenders"
  echo "A composite action's run script spans several lines, where actionlint and shellcheck cannot see it: move it into a .sh beside action.yml and run it with run: bash \"\$GITHUB_ACTION_PATH/<name>.sh\"."
  return 1
}

zizmor() {
  local inputs
  mapfile -t inputs < <(git ls-files --cached --others --exclude-standard '.github/workflows/*.yml' '.github/actions/*/action.yml')
  in_docker "$ZIZMOR_IMAGE" --no-progress --offline --config .github/zizmor.yml "${inputs[@]}"
}

run_check actionlint actionlint
run_check shellcheck shellcheck
run_check composite-runs composite_runs
run_check zizmor zizmor
run_check setup-consumer bash scripts/setup-consumer.test.sh

if (( ${#failed[@]} == 0 )); then
  echo "RESULT: PASS"
else
  echo "RESULT: FAIL (${failed[*]})"
  exit 1
fi
