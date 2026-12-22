#!/usr/bin/env bash
set -uo pipefail

script="$(cd "$(dirname "$0")" && pwd)/setup-consumer.sh"
readonly script
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
failures=0
case_name=""

stub_key() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'
}

write_stub() {
  cat > "$bin/$1" << 'EOF'
#!/usr/bin/env bash
name=$(basename "$0")
key=$(printf '%s' "$*" | tr -c 'A-Za-z0-9' '_')
if [[ " $* " == *" --input - "* || "$*" == "secret set "* ]]; then
  input=$(cat)
  printf '%s %s <<< %s\n' "$name" "$*" "$input" >> "$STUB_DIR/calls.log"
else
  printf '%s %s\n' "$name" "$*" >> "$STUB_DIR/calls.log"
  [[ "$*" != "exec "* ]] || input=$(cat)
fi
[[ -z "${input+set}" ]] || key+="__$(printf '%s' "$input" | cksum | cut -d' ' -f1)"
answer="$STUB_DIR/$name/$key"
if [[ "$name $*" == "pnpm config list --json" && ! -f "$answer.code" ]]; then
  node -e '
    const settings = { registry: "https://registry.npmjs.org/" };
    const fs = require("fs");
    const [project, ...trusted] = process.argv.slice(1);
    for (const file of [...trusted, project].filter((f) => fs.existsSync(f))) {
      for (const line of fs.readFileSync(file, "utf8").split("\n").filter((l) => l.includes("="))) {
        const at = line.indexOf("=");
        const key = line.slice(0, at);
        if (key.startsWith("//") && file === project && line.includes("${")) {
          console.error(`[WARN] Ignored project-level auth setting "${key}"`);
          continue;
        }
        settings[key] = key.startsWith("//") ? "(protected)" : line.slice(at + 1);
      }
    }
    if (process.env.pnpm_config_registry) settings.registry = process.env.pnpm_config_registry;
    console.log(JSON.stringify(settings));' .npmrc "${npm_config_userconfig:-$STUB_DIR/user.npmrc}" "${XDG_CONFIG_HOME:-$STUB_DIR/config}/pnpm/auth.ini"
  exit
fi
if [[ ! -f "$answer.code" ]]; then
  echo "stub $name: no answer for: $*${input:+ <<< $input}" >&2
  exit 99
fi
cat "$answer.out"
cat "$answer.err" >&2
if [[ -f "$answer.then" ]]; then
  target="$STUB_DIR/$name/$(cat "$answer.then")"
  cp "$answer.then.out" "$target.out"
  printf 0 > "$target.code"
  : > "$target.err"
fi
exit "$(cat "$answer.code")"
EOF
  chmod +x "$bin/$1"
}

bin="$work/bin"
mkdir "$bin"
for tool in gh npm pnpm curl; do
  write_stub "$tool"
done

package_manager() {
  printf '{"name":"root","private":true,"packageManager":"%s"}\n' "$1" > "$repo/package.json"
}

new_case() {
  case_name=$1
  local dir="$work/case$((++case_count))"
  repo="$dir/repo"
  stubs="$dir/stubs"
  mkdir -p "$repo/.github/workflows" "$repo/.changeset" "$stubs/gh" "$stubs/npm" "$stubs/pnpm" "$stubs/curl"
  : > "$stubs/calls.log"
  git init -q "$repo"
  git -C "$repo" remote add origin https://github.com/acme/widget.git
  package_manager pnpm@11.1.3
  cat > "$repo/.github/workflows/check.yml" << 'EOF'
jobs:
  check-package:
    uses: duyquangnvx/workflows/.github/workflows/check-package.yml@v1
EOF
  release_caller "$(caller_json '["main","release/*","next"]' '"with":{"environment":"release"}' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
  echo '{"baseBranch":"main","access":"public"}' > "$repo/.changeset/config.json"
  echo 'registry=https://registry.npmjs.org/' > "$repo/.npmrc"
  mkdir -p "$repo/packages/widget"
  echo '{"name":"@acme/widget","version":"1.0.0"}' > "$repo/packages/widget/package.json"
  answer_repo_view PUBLIC ADMIN
  answer gh "api repos/acme/widget/actions/permissions/workflow" \
    <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":true}'
  answer gh "api repos/acme/widget/environments/release" << 'EOF'
{"name":"release","protection_rules":[{"type":"required_reviewers","reviewers":[{"type":"User","reviewer":{"login":"me"}}]},{"type":"branch_policy"}],
 "deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}
EOF
  answer gh "api repos/acme/widget/environments/release/deployment-branch-policies?per_page=100" \
    <<< '{"total_count":3,"branch_policies":[{"name":"main","type":"branch"},{"name":"next","type":"branch"},{"name":"release/*","type":"branch"}]}'
  answer gh "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN" \
    <<< '{"name":"VERSION_PR_TOKEN","created_at":"2026-01-01T00:00:00Z"}'
  local native
  native=$(cd "$repo" && { pwd -W 2> /dev/null || pwd; })
  answer pnpm "-r ls --depth -1 --json" << EOF
[{"name":"root","path":"$native","private":true},
 {"name":"@acme/widget","version":"1.0.0","path":"$native/packages/widget","private":false}]
EOF
  answer npm "config get @acme:registry --force" <<< 'undefined'
  answer npm "config get registry --force" <<< 'https://registry.npmjs.org/'
  answer npm "$PUBLISHER_FIELD" <<< $'[\n  "github"\n]'
  answer npm "$ATTESTATIONS_FIELD" <<< "[\"$ATTESTATIONS_URL\"]"
  provenance https://github.com/acme/widget .github/workflows/release.yml | answer curl "$ATTESTATIONS_GET"
}

readonly PARSE_YAML="exec --yes --prefer-offline --loglevel=error --package=yaml@2.9.1 -- yaml --json --single --strict"
readonly TRUNK_RULES="api repos/acme/widget/rules/branches/main?per_page=100"
readonly TRUNK_BRANCH="api repos/acme/widget/branches/main"
readonly UNPROTECTED='{"name":"main","protected":false,"protection":{"enabled":false,"required_status_checks":{"enforcement_level":"off","contexts":[],"checks":[]}}}'
# shellcheck disable=SC2016 # ${{ }} is a GitHub Actions expression, not a shell one.
readonly PASSES_TOKEN='"secrets":{"version-pr-token":"${{ secrets.VERSION_PR_TOKEN }}"}'

caller_json() {
  local branches=$1 job='"uses":"duyquangnvx/workflows/.github/workflows/release.yml@v1"' field
  shift
  for field in "$@"; do
    job+=",$field"
  done
  printf '{"on":{"push":{"branches":%s}},"jobs":{"release":{%s}}}' "$branches" "$job"
}

# Writes the release caller's YAML from stdin, and $1, the JSON the yaml package gives for it, as the parser's answer.
release_caller() {
  local file="$repo/.github/workflows/release.yml"
  cat > "$file"
  answer_input npm "$PARSE_YAML" "$(cat "$file")" <<< "$1"
}

passes_no_environment() {
  release_caller "$(caller_json '["main","release/*","next"]' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
}

passes_no_version_pr_token() {
  release_caller "$(caller_json '["main","release/*","next"]' '"with":{"environment":"release"}')" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
EOF
  rm "$stubs/gh/$(stub_key "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN").code"
  answer gh "$TRUNK_RULES" <<< '[{"type":"deletion"},{"type":"pull_request","parameters":{"required_approving_review_count":0}}]'
  answer gh "$TRUNK_BRANCH" <<< "$UNPROTECTED"
}

passes_neither_environment_nor_token() {
  passes_no_version_pr_token
  release_caller "$(caller_json '["main","release/*","next"]')" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
EOF
}

answer() {
  local file
  file="$stubs/$1/$(stub_key "$2")"
  cat > "$file.out"
  printf '%s' "${3:-0}" > "$file.code"
  printf '%s' "${4:-}" > "$file.err"
}

readonly PUBLISHER_FIELD="view @acme/widget _npmUser.trustedPublisher.id --json --force"
readonly ATTESTATIONS_FIELD="view @acme/widget dist.attestations.url --json --force"
readonly ATTESTATIONS_URL="https://registry.npmjs.org/-/npm/v1/attestations/@acme%2fwidget@1.0.0"
readonly ATTESTATIONS_GET="-fsS $ATTESTATIONS_URL"
readonly PUBLIC_TRUST="npm trust github @acme/widget --file release.yml --repo acme/widget --env release --allow-publish --yes --force"
readonly PRIVATE_TRUST="npm trust github @acme/widget --file release.yml --repo acme/widget --allow-publish --yes --force"

provenance() {
  local statement
  statement=$(printf '{"_type":"https://in-toto.io/Statement/v1","predicateType":"https://slsa.dev/provenance/v1","predicate":{"buildDefinition":{"externalParameters":{"workflow":{"ref":"refs/heads/main","repository":"%s","path":"%s"}}}}}' "$1" "$2" | base64 | tr -d '\n')
  printf '{"attestations":[{"predicateType":"https://github.com/npm/attestation/tree/main/specs/publish/v0.1","bundle":{"dsseEnvelope":{"payload":"e30="}}},{"predicateType":"https://slsa.dev/provenance/v1","bundle":{"dsseEnvelope":{"payload":"%s"}}}]}\n' "$statement"
}

input_key() {
  printf '%s__%s' "$(stub_key "$1")" "$(printf '%s' "$2" | cksum | cut -d' ' -f1)"
}

answer_input() {
  local file
  file="$stubs/$1/$(input_key "$2" "$3")"
  cat > "$file.out"
  printf '%s' "${4:-0}" > "$file.code"
  printf '%s' "${5:-}" > "$file.err"
}

then_answer() {
  local file="$stubs/$1/$2"
  stub_key "$3" > "$file.then"
  cat > "$file.then.out"
}

readonly REPO_VIEW="repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission"

answer_repo_view() {
  answer gh "$REPO_VIEW" <<< "{\"nameWithOwner\":\"acme/widget\",\"visibility\":\"$1\",\"viewerPermission\":\"$2\"}"
}

not_found() {
  answer gh "$1" 1 "gh: Not Found (HTTP 404)" \
    <<< '{"message":"Not Found","documentation_url":"https://docs.github.com/rest","status":"404"}'
}

run_report() {
  output=$(cd "$repo" && PATH="$bin:$PATH" STUB_DIR="$stubs" bash "$script" "$@" 2>&1 < /dev/null)
  status=$?
}

run_with_stdin() {
  local input=$1
  shift
  output=$(cd "$repo" && printf '%s' "$input" | PATH="$bin:$PATH" STUB_DIR="$stubs" bash "$script" "$@" 2>&1)
  status=$?
}

expect_no_writes() {
  local writes
  writes=$(grep -E -- ' -X |^gh secret set |^npm trust ' "$stubs/calls.log")
  [[ -z "$writes" ]] || fail "expected no write calls, got: $writes"
}

expect_call() {
  grep -qxF -- "$1" "$stubs/calls.log" || fail "expected the call: $1; got: $(cat "$stubs/calls.log")"
}

fail() {
  echo "FAIL [$case_name]: $1"
  local line
  while IFS= read -r line; do
    echo "    | $line"
  done <<< "$output"
  failures=$((failures + 1))
}

expect_exit() {
  (( status == $1 )) || fail "expected exit $1, got $status"
}

expect_line() {
  grep -E "^$1 " <<< "$output" | grep -qF -- "$2" || fail "expected a '$1' line containing: $2"
}

expect_no_line() {
  if grep -E "^$1 " <<< "$output" | grep -qF -- "$2"; then
    fail "expected no '$1' line containing: $2"
  fi
}

expect_text() {
  grep -qF -- "$1" <<< "$output" || fail "expected output containing: $1"
}

case_count=0

new_case "a complete setup reports every step ok"
run_report
expect_exit 0
expect_no_line missing ""
expect_no_line unknown ""
expect_line ok "check-package caller: .github/workflows/check.yml"
expect_line ok "Changesets config"
expect_line ok "release caller settings: "
expect_line ok "checks on the Version PR: the release caller passes version-pr-token"

new_case "--help says what --apply changes, what the report cannot see, what it needs and its exit statuses"
run_report --help
expect_exit 0
expect_text "Actions may create and approve pull requests; the default workflow permissions stay"
expect_text "you as required reviewer when it has none, able to approve your own runs"
expect_text "the token on stdin, when the release caller passes version-pr-token"
expect_text "stops before the report, with the commands that publish it"
expect_text "npm shows them only after a one-time password"
expect_text "npm login is not needed"
expect_text "The Environment a Trusted Publisher names is not checked"
expect_text "by name only"
expect_text "gh logged in, git, node, pnpm, npm and curl"
expect_text "admin access"
expect_text "0  every step is ok or n/a"
expect_text "1  a step is missing"
expect_text "2  it could not run, or a change --apply made failed"
expect_text "3  no step is missing, but some could not be read"
[[ ! -s "$stubs/calls.log" ]] || fail "expected --help to call nothing, got: $(cat "$stubs/calls.log")"

new_case "a release caller whose push branches leave some out names them"
release_caller "$(caller_json '"main"' '"with":{"environment":"release"}' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: main # not release/* or next
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: its push branches lack release/*, next"

new_case "a release caller on a Trunk other than main is ok when it lists and passes it"
echo '{"baseBranch":"develop","access":"public"}' > "$repo/.changeset/config.json"
answer gh "api repos/acme/widget/environments/release/deployment-branch-policies?per_page=100" \
  <<< '{"total_count":3,"branch_policies":[{"name":"develop","type":"branch"},{"name":"next","type":"branch"},{"name":"release/*","type":"branch"}]}'
release_caller "$(caller_json '["develop","release/*","next"]' '"with":{"trunk":"develop","environment":"release"}' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches:
      - develop
      - release/*
      - next
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      trunk: develop
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 0
expect_line ok "release caller settings: push branches develop, release/*, next"

new_case "a release caller that lists and passes main is missing a Trunk that is not main"
echo '{"baseBranch":"develop"}' > "$repo/.changeset/config.json"
run_report
expect_exit 1
expect_line missing "release caller settings: its push branches lack develop; it passes no trunk: develop"

new_case "a public repo whose release caller passes no environment is missing it"
release_caller "$(caller_json '["main","release/*","next"]' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: it passes no environment: release, which a public repo needs"

new_case "a public repo whose release caller passes another environment is missing release"
release_caller "$(caller_json '["main","release/*","next"]' '"with":{"environment":"npm"}' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: npm
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: it passes environment: npm, not release"

new_case "a private repo whose release caller passes an environment is told to drop it"
answer_repo_view PRIVATE ADMIN
run_report
expect_exit 1
expect_line missing "release caller settings: it passes environment: release, which a private repo must not"

new_case "an input the release caller computes in an expression is unknown"
# shellcheck disable=SC2016 # ${{ }} is a GitHub Actions expression, not a shell one.
release_caller "$(caller_json '["main","release/*","next"]' '"with":{"environment":"${{ vars.ENVIRONMENT }}"}' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: ${{ vars.ENVIRONMENT }}
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 3
expect_line unknown "release caller settings: it passes environment: \${{ vars.ENVIRONMENT }}, an expression"

new_case "push branches with an exclusion are unknown"
release_caller "$(caller_json '["main","release/*","next","!release/0"]' '"with":{"environment":"release"}' "$PASSES_TOKEN")" << 'EOF'
on:
  push:
    branches: [main, "release/*", next, "!release/0"]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 3
expect_line unknown "release caller settings: its push branches exclude !release/0"

new_case "a release caller on every push names no branches"
release_caller "{\"on\":\"push\",\"jobs\":{\"release\":{\"uses\":\"duyquangnvx/workflows/.github/workflows/release.yml@v1\",\"with\":{\"environment\":\"release\"},$PASSES_TOKEN}}}" << 'EOF'
on: push
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: its push names no branches"

new_case "a release caller that lists push among its events names no branches"
release_caller "{\"on\":[\"push\",\"workflow_dispatch\"],\"jobs\":{\"release\":{\"uses\":\"duyquangnvx/workflows/.github/workflows/release.yml@v1\",\"with\":{\"environment\":\"release\"},$PASSES_TOKEN}}}" << 'EOF'
on: [push, workflow_dispatch]
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: its push names no branches"

new_case "a release caller with an empty push names no branches"
release_caller "{\"on\":{\"push\":null,\"workflow_dispatch\":null},\"jobs\":{\"release\":{\"uses\":\"duyquangnvx/workflows/.github/workflows/release.yml@v1\",\"with\":{\"environment\":\"release\"},$PASSES_TOKEN}}}" << 'EOF'
on:
  push:
  workflow_dispatch:
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: its push names no branches"

new_case "a release caller that never runs on push is missing it"
release_caller "{\"on\":{\"workflow_dispatch\":null},\"jobs\":{\"release\":{\"uses\":\"duyquangnvx/workflows/.github/workflows/release.yml@v1\",\"with\":{\"environment\":\"release\"},$PASSES_TOKEN}}}" << 'EOF'
on:
  workflow_dispatch:
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with:
      environment: release
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: it does not run on push"

new_case "a release caller that calls release only in a comment is missing the call"
release_caller '{"on":{"push":{"branches":["main","release/*","next"]}},"jobs":{"release":{"uses":"acme/other/.github/workflows/release.yml@v1"}}}' << 'EOF'
on:
  push:
    branches: [main, "release/*", next]
jobs:
  release:
    # uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    uses: acme/other/.github/workflows/release.yml@v1
EOF
run_report
expect_exit 1
expect_line missing "release caller settings: no job calls duyquangnvx/workflows/.github/workflows/release.yml"

parser_fails() {
  answer_input npm "$PARSE_YAML" "$(cat "$repo/.github/workflows/release.yml")" 1 "$1" <<< ''
}

new_case "a release caller is unknown when the YAML parser cannot be fetched"
parser_fails $'npm error code ECONNREFUSED\nnpm error FetchError: request to https://registry.npmjs.org/yaml failed, reason: connect ECONNREFUSED\nnpm error     at ClientRequest'
run_report
expect_exit 3
expect_line unknown "release caller settings: .github/workflows/release.yml could not be parsed: npm error FetchError: request to https://registry.npmjs.org/yaml failed, reason: connect ECONNREFUSED"

new_case "a release caller that is not valid YAML is unknown, naming the fault"
parser_fails $'file:///npx/yaml/bin.mjs:10\n  } else if (error) throw error\n\nYAMLParseError: Flow sequence must end with a ] at line 2, column 1:\n'
run_report
expect_exit 3
expect_line unknown "could not be parsed: YAMLParseError: Flow sequence must end with a ] at line 2, column 1"

new_case "a release caller that is not a workflow is unknown"
release_caller '"uses: duyquangnvx/workflows/.github/workflows/release.yml@v1"' \
  <<< "'uses: duyquangnvx/workflows/.github/workflows/release.yml@v1'"
run_report
expect_exit 3
expect_line unknown "release caller settings: expected .github/workflows/release.yml to be a workflow"

# Writes a release caller that is complete but for $1, extra JSON fields of its push, and $2, extra JSON fields of its job.
release_caller_with() {
  local branches=$1 push=${2:-} job=${3:-}
  release_caller "{\"on\":{\"push\":{\"branches\":$branches$push}},\"jobs\":{\"release\":{\"uses\":\"duyquangnvx/workflows/.github/workflows/release.yml@v1\",\"with\":{\"environment\":\"release\"},$PASSES_TOKEN$job}}}" << EOF
on: { push: { "branches": $branches$push } }
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    with: { "environment": "release" }
    $PASSES_TOKEN
    # $job
EOF
}

new_case "a push pattern that may cover a branch it does not name is unknown, not missing"
release_caller_with '["main","release/**","next"]'
run_report
expect_exit 3
expect_line unknown "release caller settings: its push branches may cover release/* through release/**, which this does not evaluate"
release_caller_with '["**"]'
run_report
expect_exit 3
expect_line unknown "release caller settings: its push branches may cover main, release/*, next through **, which this does not evaluate"

new_case "a push pattern that cannot cover a branch leaves that branch missing, beside the one it may cover"
release_caller_with '["mai?n","release/1.*"]'
run_report
expect_exit 1
expect_line missing "release caller settings: its push branches lack release/*, next"
expect_line unknown "release caller settings: its push branches may cover main through mai?n, which this does not evaluate"

new_case "a push filtered by path is unknown"
for filter in paths paths-ignore; do
  release_caller_with '["main","release/*","next"]' ",\"$filter\":[\"packages/**\"]"
  run_report
  expect_exit 3
  expect_line unknown "release caller settings: its push has $filter, which this does not evaluate"
done

new_case "a job that calls release only under a condition is unknown"
release_caller_with '["main","release/*","next"]' '' ",\"if\":\"github.actor != 'bot'\""
run_report
expect_exit 3
expect_line unknown "release caller settings: its job release has an if, which this does not evaluate"

new_case "a release caller with both a missing and an unknown setting reports both"
release_caller_with '["main","!release/0"]'
run_report
expect_exit 1
expect_line missing "release caller settings: its push branches lack release/*, next"
expect_line unknown "release caller settings: its push branches exclude !release/0"

new_case "a version-pr-token passed in a flow map under a quoted key needs its secret"
release_caller "$(caller_json '["main","release/*","next"]' '"with":{"environment":"release"}' "$PASSES_TOKEN")" << 'EOF'
on: { push: { branches: [main, "release/*", next] } }
jobs:
  release: { uses: duyquangnvx/workflows/.github/workflows/release.yml@v1, with: { environment: release }, secrets: { "version-pr-token": "${{ secrets.VERSION_PR_TOKEN }}" } }
EOF
run_report
expect_exit 0
expect_line ok "secret VERSION_PR_TOKEN"

new_case "a release caller that cannot be parsed leaves the secret unknown, and --apply saves none"
parser_fails $'YAMLParseError: Flow sequence must end with a ] at line 2, column 1:\n'
run_report
expect_exit 3
expect_line unknown "secret VERSION_PR_TOKEN: .github/workflows/release.yml could not be parsed: YAMLParseError: Flow sequence must end with a ]"
run_with_stdin "a-token" --apply
expect_exit 3
expect_no_writes
expect_line unknown "secret VERSION_PR_TOKEN: .github/workflows/release.yml could not be parsed"
expect_no_line n/a "secret VERSION_PR_TOKEN"

new_case "a run parses the release caller once, with --apply too"
run_report --apply
expect_exit 0
(( $(grep -cF -- "$PARSE_YAML" "$stubs/calls.log") == 1 )) || fail "expected one parse, got: $(cat "$stubs/calls.log")"

new_case "a repo without a release caller has no settings to report"
rm "$repo/.github/workflows/release.yml"
run_report
expect_exit 1
expect_line missing "release caller: .github/workflows/release.yml"
expect_line n/a "release caller settings: no release caller"

new_case "a root package.json without packageManager is missing its pnpm version, with what to set"
echo '{"name":"root","private":true}' > "$repo/package.json"
run_report
expect_exit 1
expect_line missing 'pnpm version: the root package.json has no packageManager; set it to "pnpm@<version>", an exact version from 11.1.3 on'
expect_line missing "docs/setup.md#1-use-pnpm-1113-or-later"

new_case "a pnpm version older than 11.1.3 is missing, prereleases of 11.1.3 included"
for old in 11.1.2 10.33.0 11.1.3-rc.0; do
  package_manager "pnpm@$old"
  run_report
  expect_exit 1
  expect_line missing "pnpm version: packageManager is pnpm@$old; set it to"
done

new_case "a pnpm version from 11.1.3 on is ok, with a prerelease of a later version or corepack's hash"
for new in 11.10.0 12.0.0 11.2.0-beta.1; do
  package_manager "pnpm@$new"
  run_report
  expect_exit 0
  expect_line ok "pnpm version: pnpm@$new"
done
package_manager "pnpm@11.1.3+sha512.c85357fe17ca"
run_report
expect_exit 0
expect_line ok "pnpm version: pnpm@11.1.3"
expect_no_line ok "sha512"

new_case "a package manager other than pnpm, or a pnpm that is not one exact version, is missing pnpm"
for other in yarn@4.9.2 pnpm@^11.1.3 pnpm@11.1.3.4; do
  package_manager "$other"
  run_report
  expect_exit 1
  expect_line missing "pnpm version: packageManager is $other; set it to"
done

new_case "a repo without a root package.json is missing its pnpm version"
rm "$repo/package.json"
run_report
expect_exit 1
expect_line missing "pnpm version: no package.json at the repository root; add one whose packageManager is"

new_case "a root package.json that is not JSON leaves the pnpm version unknown"
echo '{"packageManager": "pnpm@11.1.3",}' > "$repo/package.json"
run_report
expect_exit 3
expect_line unknown 'pnpm version: the root package.json: expected JSON, got: {"packageManager"'

new_case "a missing check-package caller is reported"
rm "$repo/.github/workflows/check.yml"
run_report
expect_exit 1
expect_line missing "check-package caller"

new_case "a release caller under another name than the default is missing, naming the file that calls it"
mv "$repo/.github/workflows/release.yml" "$repo/.github/workflows/publish.yml"
run_report
expect_exit 1
expect_line missing "release caller: .github/workflows/release.yml"
expect_line missing "--workflow publish.yml"

new_case "--workflow names the release caller"
mv "$repo/.github/workflows/release.yml" "$repo/.github/workflows/publish.yml"
provenance https://github.com/acme/widget .github/workflows/publish.yml | answer curl "$ATTESTATIONS_GET"
run_report --workflow publish.yml
expect_exit 0
expect_line ok "release caller: .github/workflows/publish.yml"

new_case "--workflow takes only a file name ending in .yml or .yaml"
run_report --workflow .github/workflows/release.yml
expect_exit 2
expect_text "--workflow expects"

new_case "a repo without a Changesets config is missing it"
rm "$repo/.changeset/config.json"
run_report
expect_exit 1
expect_line missing "Changesets config: no .changeset/config.json; run pnpm add -Dw @changesets/cli@^3, then pnpm changeset init"
expect_text "docs/setup.md#3-add-changesets"

widget_package() {
  mkdir -p "$repo/packages/widget"
  echo "$1" > "$repo/packages/widget/package.json"
}

restricted_access_with_package() {
  echo "{\"baseBranch\":\"main\",\"access\":\"restricted\"${2:-}}" > "$repo/.changeset/config.json"
  widget_package "$1"
}

new_case "a Changesets config that leaves access unset is missing it for a public scoped package"
echo '{"baseBranch":"main"}' > "$repo/.changeset/config.json"
widget_package '{"name":"@acme/widget","version":"1.0.0"}'
run_report
expect_exit 1
expect_line missing "Changesets config: access is unset, so Changesets releases @acme/widget as restricted; set \"access\": \"public\" in .changeset/config.json"
expect_text "docs/setup.md#3-add-changesets"

new_case "a Changesets config with restricted access is missing public access for a public scoped package"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}'
run_report
expect_exit 1
expect_line missing "Changesets config: access is restricted, so Changesets releases @acme/widget as restricted"

new_case "a Changesets config with restricted access is ok when publishConfig.access makes the package public"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0","publishConfig":{"access":"public"}}'
run_report
expect_exit 0
expect_line ok "Changesets config"

new_case "a Changesets config with restricted access is ok when publishConfig.access makes the package restricted on purpose"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0","publishConfig":{"access":"restricted"}}'
run_report
expect_exit 0
expect_line ok "Changesets config"

new_case "a Changesets config with restricted access is ok for a scoped package on another registry than npmjs.org"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}'
answer npm "config get @acme:registry --force" <<< 'https://gitlab.example.com/api/v4/packages/npm/'
run_report
expect_exit 0
expect_line ok "Changesets config"

new_case "a Changesets config with restricted access is ok in a private repo"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}'
answer_repo_view PRIVATE ADMIN
passes_no_environment
run_report
expect_exit 0
expect_line ok "Changesets config"

new_case "a Changesets config with restricted access is ok for a package it ignores"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}' ',"ignore":["@acme/wid*"]'
run_report
expect_exit 0
expect_line ok "Changesets config"

new_case "a Changesets config with restricted access is missing public access for a package its ignore takes back out"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}' ',"ignore":["@acme/*","!@acme/widget"]'
run_report
expect_exit 1
expect_line missing "so Changesets releases @acme/widget as restricted"

new_case "a Changesets config with restricted access is ok for a package without a version, which Changesets skips"
restricted_access_with_package '{"name":"@acme/widget"}'
run_report
expect_exit 0
expect_line ok "Changesets config"

new_case "a Changesets config with restricted access is ok for an unscoped package"
restricted_access_with_package '{"name":"widget","version":"1.0.0"}'
answer pnpm "-r ls --depth -1 --json" <<< "[{\"name\":\"widget\",\"version\":\"1.0.0\",\"path\":\"$repo/packages/widget\",\"private\":false}]"
run_report
expect_line ok "Changesets config"
expect_no_line missing "Changesets config"

new_case "a Changesets config is unknown when a package's registry cannot be read"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}'
answer npm "config get @acme:registry --force" 1 "npm error broken .npmrc" <<< ''
run_report
expect_exit 3
expect_line unknown "Changesets config: npm config get @acme:registry failed: npm error broken .npmrc"

new_case "a Changesets config reports the packages it leaves restricted and every package it cannot read"
echo '{"baseBranch":"main","access":"restricted"}' > "$repo/.changeset/config.json"
mkdir -p "$repo/packages/one" "$repo/packages/two"
echo '{' > "$repo/packages/one/package.json"
echo '[' > "$repo/packages/two/package.json"
answer pnpm "-r ls --depth -1 --json" << EOF
[{"name":"@acme/one","path":"$repo/packages/one"},{"name":"@acme/widget","path":"$repo/packages/widget"},{"name":"@acme/two","path":"$repo/packages/two"}]
EOF
run_report
expect_exit 1
expect_line missing "Changesets config: access is restricted, so Changesets releases @acme/widget as restricted"
expect_line unknown "Changesets config: packages/one/package.json: expected JSON, got: {"
expect_line unknown "packages/two/package.json: expected JSON, got: ["

new_case "a Changesets config is unknown when the packages cannot be listed"
restricted_access_with_package '{"name":"@acme/widget","version":"1.0.0"}'
answer pnpm "-r ls --depth -1 --json" 1 "ERR_PNPM_BROKEN" <<< ''
run_report
expect_exit 3
expect_line unknown "Changesets config: pnpm -r ls failed: ERR_PNPM_BROKEN"

new_case "Actions that may not approve pull requests are missing"
answer gh "api repos/acme/widget/actions/permissions/workflow" \
  <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}'
run_report
expect_exit 1
expect_line missing "Actions may create and approve pull requests"

new_case "a public repo without the release Environment is missing it"
not_found "api repos/acme/widget/environments/release"
run_report
expect_exit 1
expect_line missing "Environment release: does not exist"

new_case "an Environment without a required reviewer is missing one"
answer gh "api repos/acme/widget/environments/release" \
  <<< '{"name":"release","protection_rules":[],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}'
run_report
expect_exit 1
expect_line missing "Environment release: no required reviewer"

new_case "an Environment open to every branch is missing its branch policies"
answer gh "api repos/acme/widget/environments/release" \
  <<< '{"name":"release","protection_rules":[{"type":"required_reviewers","reviewers":[{"type":"User"}]}],"deployment_branch_policy":null}'
run_report
expect_exit 1
expect_line missing "Environment release: allows every branch"

new_case "an Environment whose branch policies leave out next names it"
answer gh "api repos/acme/widget/environments/release/deployment-branch-policies?per_page=100" \
  <<< '{"total_count":2,"branch_policies":[{"name":"main","type":"branch"},{"name":"release/*","type":"branch"}]}'
run_report
expect_exit 1
expect_line missing "Environment release: no deployment branch policy for next, so GitHub rejects a publish from there"

new_case "the Trunk comes from the Changesets baseBranch"
echo '{"baseBranch":"develop"}' > "$repo/.changeset/config.json"
run_report
expect_exit 1
expect_line missing "no deployment branch policy for develop"
expect_no_line missing "for main"

new_case "a private repo is not asked for an Environment, and its package's Trusted Publishing needs no provenance"
answer_repo_view PRIVATE ADMIN
passes_no_environment
rm "$stubs/gh/$(stub_key "api repos/acme/widget/environments/release").code"
rm "$stubs/npm/$(stub_key "$ATTESTATIONS_FIELD").code"
run_report
expect_exit 0
expect_line n/a "Environment release: not applicable in a private repo, where merging the Version PR is the only gate"
expect_line ok "@acme/widget: latest version published by Trusted Publishing from GitHub Actions"

new_case "a repo without the secret VERSION_PR_TOKEN is missing it"
not_found "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN"
run_report
expect_exit 1
expect_line missing "secret VERSION_PR_TOKEN"

new_case "a release caller that passes no version-pr-token needs no secret"
passes_no_version_pr_token
run_report
expect_exit 0
expect_line n/a "secret VERSION_PR_TOKEN: the release caller passes no version-pr-token"

new_case "a release caller that passes no version-pr-token needs no admin access for the secret"
passes_neither_environment_nor_token
answer_repo_view PRIVATE WRITE
rm "$stubs/gh/$(stub_key "api repos/acme/widget/actions/permissions/workflow").code"
run_report
expect_exit 3
expect_line n/a "secret VERSION_PR_TOKEN"
expect_no_line unknown "secret VERSION_PR_TOKEN"

new_case "a Trunk without required checks needs no version-pr-token"
passes_no_version_pr_token
run_report
expect_exit 0
expect_line ok "checks on the Version PR: main requires none"

new_case "a release caller that passes no version-pr-token is missing it when a ruleset requires checks on the Trunk"
passes_no_version_pr_token
answer gh "$TRUNK_RULES" \
  <<< '[{"type":"deletion"},{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"gate","integration_id":15368}]}}]'
run_report
expect_exit 1
expect_line missing "checks on the Version PR: main requires checks, which do not run on a Version PR the release caller opens without version-pr-token"

new_case "a release caller that passes no version-pr-token is missing it when branch protection requires checks on the Trunk"
passes_no_version_pr_token
answer gh "$TRUNK_BRANCH" \
  <<< '{"name":"main","protected":true,"protection":{"enabled":true,"required_status_checks":{"enforcement_level":"non_admins","contexts":["build"],"checks":[{"context":"build","app_id":null}]}}}'
run_report
expect_exit 1
expect_line missing "checks on the Version PR: main requires checks"

no_rules_on_this_plan() {
  answer gh "$TRUNK_RULES" 1 "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" \
    <<< '{"message":"Upgrade to GitHub Pro or make this repository public to enable this feature.","status":"403"}'
}

new_case "a private repo whose plan has no rulesets requires no checks"
answer_repo_view PRIVATE ADMIN
passes_neither_environment_nor_token
no_rules_on_this_plan
run_report
expect_exit 0
expect_line ok "checks on the Version PR: main requires none"

new_case "required checks are unknown when a protected Trunk's rules cannot be read"
passes_no_version_pr_token
answer gh "$TRUNK_RULES" 1 "gh: Server Error (HTTP 502)" <<< '{"message":"Server Error","status":"502"}'
answer gh "$TRUNK_BRANCH" \
  <<< '{"name":"main","protected":true,"protection":{"enabled":false,"required_status_checks":{"enforcement_level":"off","contexts":[],"checks":[]}}}'
run_report
expect_exit 3
expect_line unknown "checks on the Version PR: GET repos/acme/widget/rules/branches/main?per_page=100 failed: gh: Server Error (HTTP 502)"

new_case "required checks are unknown for a Trunk GitHub does not have"
passes_no_version_pr_token
answer gh "$TRUNK_RULES" <<< '[]'
answer gh "$TRUNK_BRANCH" 1 "gh: Branch not found (HTTP 404)" <<< '{"message":"Branch not found","status":"404"}'
run_report
expect_exit 3
expect_line unknown "checks on the Version PR: acme/widget has no branch main"

new_case "required checks are unknown when the Trunk's rules have an unexpected shape"
passes_no_version_pr_token
for rules in null '{}' '"text"' '[null]' '[{}]' '[{"type":"required_status_checks"}]' 'not JSON'; do
  answer gh "$TRUNK_RULES" <<< "$rules"
  run_report
  expect_exit 3
  expect_line unknown "checks on the Version PR: expected GET repos/acme/widget/rules/branches/main?per_page=100 to give a list of rules"
done

new_case "required checks are unknown when the Trunk's branch has an unexpected shape"
passes_no_version_pr_token
for branch in null '[]' '{"name":"main"}' '{"name":"main","protected":true}' '{"protected":true,"protection":{"required_status_checks":{"contexts":3}}}' 'not JSON'; do
  answer gh "$TRUNK_BRANCH" <<< "$branch"
  run_report
  expect_exit 3
  expect_line unknown "checks on the Version PR: expected GET repos/acme/widget/branches/main to say whether main is protected and by which checks"
done

new_case "settings only an admin can read are unknown to anyone else"
answer_repo_view PUBLIC WRITE
rm "$stubs/gh/$(stub_key "api repos/acme/widget/actions/permissions/workflow").code"
rm "$stubs/gh/$(stub_key "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN").code"
run_report
expect_exit 3
expect_line unknown "Actions may create and approve pull requests: needs admin access"
expect_line unknown "secret VERSION_PR_TOKEN: needs admin access"

new_case "an origin that is not a GitHub repository gh can read stops the report"
answer gh "$REPO_VIEW" 1 \
  "GraphQL: Could not resolve to a Repository with the name 'acme/widget'." <<< ''
run_report
expect_exit 2
expect_text "Could not resolve to a Repository"

npm_error() {
  printf '{\n  "error": {\n    "code": "%s",\n    "summary": "%s",\n    "detail": ""\n  }\n}\n' "$1" "$2"
}

new_case "a package that was never published is missing its first publish"
npm_error E404 "Not Found - GET https://registry.npmjs.org/@acme%2fwidget - Not found" \
  | answer npm "$PUBLISHER_FIELD" 1
run_report
expect_exit 1
expect_line missing "@acme/widget: never published"
expect_line missing "packages/widget"
expect_no_line ok "root"
expect_no_line missing "root"

new_case "a package whose latest version was not published by Trusted Publishing is missing one, with the line that adds it"
answer npm "$PUBLISHER_FIELD" <<< ''
run_report
expect_exit 1
expect_line missing "@acme/widget: latest version not published by Trusted Publishing; add a Trusted Publisher for acme/widget, release.yml, Environment release by running this in your terminal"
expect_text "  $PUBLIC_TRUST"
expect_text "if you already added it, it shows here after the first Release from CI (https://github.com/duyquangnvx/workflows/blob/v1/docs/setup.md#add-the-trusted-publishers)"
expect_no_writes

new_case "Trusted Publishing from another repo's or workflow's provenance does not count, naming it"
provenance https://github.com/acme/other .github/workflows/ci.yml | answer curl "$ATTESTATIONS_GET"
run_report
expect_exit 1
expect_line missing "@acme/widget: latest version published by Trusted Publishing from acme/other .github/workflows/ci.yml, not acme/widget .github/workflows/release.yml"
expect_text "  $PUBLIC_TRUST"

new_case "a public repo's Trusted Publishing without provenance does not show its workflow"
answer npm "$ATTESTATIONS_FIELD" <<< ''
run_report
expect_exit 1
expect_line missing "@acme/widget: latest version published by Trusted Publishing without provenance, which would name its repo and workflow"

new_case "attestations the registry does not serve leave the Trusted Publisher unknown"
answer curl "$ATTESTATIONS_GET" 22 "curl: (22) The requested URL returned error: 503" <<< ''
run_report
expect_exit 3
expect_line unknown "@acme/widget: Trusted Publisher unknown: GET $ATTESTATIONS_URL failed: curl: (22)"

new_case "an answer npm view gives that is not JSON leaves the Trusted Publisher unknown"
answer npm "$PUBLISHER_FIELD" <<< 'Unexpected maintenance page'
run_report
expect_exit 3
expect_line unknown "@acme/widget: Trusted Publisher unknown: expected JSON, got: Unexpected maintenance page"

new_case "a package whose scope maps to a registry other than npmjs.org needs no Trusted Publisher"
answer npm "config get @acme:registry --force" <<< 'https://gitlab.example.com/api/v4/packages/npm/'
rm "$stubs/npm/$(stub_key "$PUBLISHER_FIELD").code"
run_report
expect_exit 0
expect_line n/a "@acme/widget: Trusted Publisher not applicable: https://gitlab.example.com/api/v4/packages/npm/ is not npmjs.org"

new_case "a package whose publishConfig names a registry other than npmjs.org needs no Trusted Publisher"
mkdir -p "$repo/packages/widget"
echo '{"name":"@acme/widget","publishConfig":{"registry":"https://npm.example.com/"}}' > "$repo/packages/widget/package.json"
echo '@acme:registry=https://npm.example.com/' > "$repo/.npmrc"
rm "$stubs/npm/$(stub_key "$PUBLISHER_FIELD").code"
run_report
expect_exit 0
expect_line n/a "@acme/widget: Trusted Publisher not applicable: https://npm.example.com/ is not npmjs.org"

new_case "a registry only the user's own .npmrc maps is missing from the project's"
echo '@acme:registry=https://npm.example.com/' > "$stubs/user.npmrc"
run_report
expect_exit 1
expect_line missing ".npmrc registries: @acme/widget publishes to https://npm.example.com, but the project's .npmrc gives it https://registry.npmjs.org"

new_case "a registry only pnpm's environment sets is missing from the project's .npmrc"
rm "$repo/.npmrc"
pnpm_config_registry=https://npm.example.com/ run_report
expect_exit 1
expect_line missing ".npmrc registries: @acme/widget publishes to https://npm.example.com, but the project's .npmrc gives it https://registry.npmjs.org"

new_case "an Agent CLI's publishConfig may name the .npmrc's registry, with or without its trailing slash"
echo '@acme:registry=https://gitlab.example.com/api/v4/packages/npm' > "$repo/.npmrc"
echo '@acme:registry=https://elsewhere.example.com/' > "$stubs/user.npmrc"
widget_package '{"name":"@acme/widget","publishConfig":{"registry":"https://GitLab.example.com/api/v4/packages/npm/"}}'
run_report
expect_exit 0
expect_line ok ".npmrc registries"

new_case "a publishConfig that names another registry than the .npmrc's is missing its mapping"
echo '@acme:registry=https://gitlab.example.com/npm/' > "$repo/.npmrc"
widget_package '{"name":"@acme/widget","publishConfig":{"registry":"https://npm.example.com/"}}'
run_report
expect_exit 1
expect_line missing ".npmrc registries: @acme/widget's publishConfig names https://npm.example.com, but the project's .npmrc gives it https://gitlab.example.com/npm"

new_case "a publishConfig that names a registry for the package's scope is held to the .npmrc too"
widget_package '{"name":"@acme/widget","publishConfig":{"@acme:registry":"https://npm.example.com/"}}'
run_report
expect_exit 1
expect_line missing ".npmrc registries: @acme/widget's publishConfig names https://npm.example.com, but the project's .npmrc gives it https://registry.npmjs.org"

new_case "a token in the project's .npmrc is missing its removal, naming the setting and never the token"
echo '//npm.example.com/:_authToken=s3cret-token' >> "$repo/.npmrc"
echo '//user.example.com/:_authToken=user-token' > "$stubs/user.npmrc"
run_report
expect_exit 1
expect_line missing ".npmrc registries: the project's .npmrc holds a token (//npm.example.com/:_authToken)"
expect_no_line missing "user.example.com"
grep -qF s3cret-token <<< "$output" && fail "expected the token nowhere in the output"

new_case "a password in a registry's URL is a token, never shown"
echo '@acme:registry=https://me:s3cret-token@npm.example.com/' > "$repo/.npmrc"
run_report
expect_exit 1
expect_line missing ".npmrc registries: the project's .npmrc holds a token (@acme:registry)"
grep -qF s3cret-token <<< "$output" && fail "expected the token nowhere in the output"

new_case "a token the project's .npmrc takes from an environment variable is missing its removal"
# shellcheck disable=SC2016 # ${NPM_TOKEN} is npm's syntax, not a shell expansion.
printf '%s\n' '//registry.npmjs.org/:_authToken=${NPM_TOKEN}' '//npm.example.com/:_authToken=${OTHER_TOKEN}' >> "$repo/.npmrc"
run_report
expect_exit 1
expect_line missing ".npmrc registries: the project's .npmrc holds a token (//registry.npmjs.org/:_authToken, //npm.example.com/:_authToken)"

new_case "a token as the user name in a registry's URL is a token, never shown"
echo '@acme:registry=https://s3cret-token@npm.example.com/' > "$repo/.npmrc"
answer npm "config get @acme:registry --force" <<< 'https://s3cret-token@npm.example.com/'
run_report
expect_exit 1
expect_line missing ".npmrc registries: the project's .npmrc holds a token (@acme:registry)"
expect_line n/a "@acme/widget: Trusted Publisher not applicable: https://npm.example.com/ is not npmjs.org"
grep -qF s3cret-token <<< "$output" && fail "expected the token nowhere in the output"

new_case "a repo without .npmrc whose packages publish to npmjs.org needs none"
rm "$repo/.npmrc"
run_report
expect_exit 0
expect_line n/a ".npmrc registries: no .npmrc, and every Publishable package publishes to npmjs.org"

new_case "an .npmrc pnpm cannot read leaves the registries unknown, without showing what pnpm says"
answer pnpm "config list --json" 1 "cannot parse s3cret-token" <<< 's3cret-token'
run_report
expect_exit 3
expect_line unknown ".npmrc registries: pnpm config list failed"
grep -qF s3cret-token <<< "$output" && fail "expected the token nowhere in the output"

new_case "a pnpm config list that is not an object with a registry leaves the registries unknown"
for printed in null '[]' '{}' '"text"' 'not JSON'; do
  answer pnpm "config list --json" <<< "$printed"
  run_report
  expect_exit 3
  expect_line unknown ".npmrc registries: expected pnpm config list to print a JSON object with a registry"
done

new_case "a package.json that is not JSON leaves the registries unknown"
widget_package '{'
run_report
expect_exit 3
expect_line unknown ".npmrc registries: expected packages/widget/package.json to be JSON"

new_case "a workspace pnpm cannot list leaves its packages unknown"
answer pnpm "-r ls --depth -1 --json" 1 "ERR_PNPM_NO_PKG_MANIFEST No package.json found" <<< ''
run_report
expect_exit 3
expect_line unknown "Publishable packages: pnpm -r ls failed: ERR_PNPM_NO_PKG_MANIFEST"
expect_line unknown ".npmrc registries: pnpm -r ls failed: ERR_PNPM_NO_PKG_MANIFEST"

new_case "the report only reads"
run_report
if grep -vE '^(gh repo view [^ ]+ --json [a-zA-Z,]+|gh api [^ ]+|npm config get [^ ]+ --force|npm view [^ ]+ [a-zA-Z_.]+ --json --force|npm '"$PARSE_YAML"'|curl -fsS [^ ]+|pnpm -r ls --depth -1 --json|pnpm config list --json)$' "$stubs/calls.log" | grep -q .; then
  fail "expected only reads, got: $(cat "$stubs/calls.log")"
fi

new_case "an empty public repo is missing every step but the secret, which no caller asks for"
rm "$repo/package.json" "$repo/.changeset/config.json" "$repo/.github/workflows/check.yml" "$repo/.github/workflows/release.yml" "$repo/.npmrc"
answer gh "api repos/acme/widget/actions/permissions/workflow" \
  <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}'
not_found "api repos/acme/widget/environments/release"
npm_error E404 "Not Found" | answer npm "$PUBLISHER_FIELD" 1
run_report
expect_exit 1
expect_no_line ok ""
expect_no_line unknown ""
(( $(grep -c '^missing ' <<< "$output") == 7 )) || fail "expected 7 missing steps"
expect_line n/a "secret VERSION_PR_TOKEN"

readonly PERMISSIONS_PUT="api -X PUT repos/acme/widget/actions/permissions/workflow --input -"

new_case "--apply lets Actions approve pull requests, keeping the default workflow permissions"
answer gh "api repos/acme/widget/actions/permissions/workflow" \
  <<< '{"default_workflow_permissions":"write","can_approve_pull_request_reviews":false}'
body='{"default_workflow_permissions":"write","can_approve_pull_request_reviews":true}'
answer_input gh "$PERMISSIONS_PUT" "$body" <<< ''
then_answer gh "$(input_key "$PERMISSIONS_PUT" "$body")" "api repos/acme/widget/actions/permissions/workflow" <<< "$body"
run_report --apply
expect_exit 0
expect_call "gh $PERMISSIONS_PUT <<< $body"
expect_line applied "Actions may create and approve pull requests"
expect_line ok "Actions may create and approve pull requests"

readonly ENVIRONMENT_PUT="api -X PUT repos/acme/widget/environments/release --input -"
readonly POLICIES="api repos/acme/widget/environments/release/deployment-branch-policies?per_page=100"

policy_post() {
  printf 'api -X POST repos/acme/widget/environments/release/deployment-branch-policies -f name=%s -f type=branch' "$1"
}

answer_policy_post() {
  local branch=$1 list="" name
  shift
  for name in "$@"; do
    list+="${list:+,}{\"name\":\"$name\",\"type\":\"branch\"}"
  done
  answer gh "$(policy_post "$branch")" <<< "{\"name\":\"$branch\",\"type\":\"branch\"}"
  then_answer gh "$(stub_key "$(policy_post "$branch")")" "$POLICIES" <<< "{\"total_count\":$#,\"branch_policies\":[$list]}"
}

new_case "--apply creates the release Environment of a public repo, with you as reviewer and the Trunk, Line and Prerelease branches"
not_found "api repos/acme/widget/environments/release"
answer gh "api user" <<< '{"login":"me","id":42}'
body='{"prevent_self_review":false,"reviewers":[{"type":"User","id":42}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}'
answer_input gh "$ENVIRONMENT_PUT" "$body" <<< '{"name":"release"}'
then_answer gh "$(input_key "$ENVIRONMENT_PUT" "$body")" "api repos/acme/widget/environments/release" << 'EOF'
{"name":"release","protection_rules":[{"type":"required_reviewers","prevent_self_review":false,"reviewers":[{"type":"User","reviewer":{"login":"me","id":42}}]},{"type":"branch_policy"}],
 "deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}
EOF
answer gh "$POLICIES" <<< '{"total_count":0,"branch_policies":[]}'
answer_policy_post main main
answer_policy_post "release/*" main "release/*"
answer_policy_post next main "release/*" next
run_report --apply
expect_exit 0
expect_call "gh $ENVIRONMENT_PUT <<< $body"
expect_call "gh $(policy_post main)"
expect_call "gh $(policy_post "release/*")"
expect_call "gh $(policy_post next)"
expect_line applied "Environment release"
expect_line ok "Environment release: required reviewer"

new_case "--apply adds only the deployment branch policies an Environment lacks"
answer gh "$POLICIES" <<< '{"total_count":1,"branch_policies":[{"name":"main","type":"branch"}]}'
answer_policy_post "release/*" main "release/*"
answer_policy_post next main "release/*" next
run_report --apply
expect_exit 0
expect_call "gh $(policy_post "release/*")"
expect_call "gh $(policy_post next)"
grep -qF -- "$(policy_post main)" "$stubs/calls.log" && fail "expected no POST for main, which exists"
grep -qF -- "$ENVIRONMENT_PUT" "$stubs/calls.log" && fail "expected no PUT of an Environment that has a reviewer and branch policies"
expect_line ok "Environment release: required reviewer"

new_case "--apply keeps an Environment's reviewers, self-review rule, wait timer and admin bypass when it limits its branches"
answer gh "api repos/acme/widget/environments/release" << 'EOF'
{"name":"release","can_admins_bypass":false,"protection_rules":[{"type":"wait_timer","wait_timer":5},{"type":"required_reviewers","prevent_self_review":true,"reviewers":[{"type":"Team","reviewer":{"slug":"core","id":7}}]}],
 "deployment_branch_policy":null}
EOF
body='{"wait_timer":5,"can_admins_bypass":false,"prevent_self_review":true,"reviewers":[{"type":"Team","id":7}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}'
answer_input gh "$ENVIRONMENT_PUT" "$body" <<< '{"name":"release"}'
then_answer gh "$(input_key "$ENVIRONMENT_PUT" "$body")" "api repos/acme/widget/environments/release" << 'EOF'
{"name":"release","protection_rules":[{"type":"required_reviewers","reviewers":[{"type":"Team","reviewer":{"slug":"core","id":7}}]}],
 "deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}
EOF
run_report --apply
expect_exit 0
expect_call "gh $ENVIRONMENT_PUT <<< $body"
expect_line ok "Environment release: required reviewer"

new_case "--apply gives a private repo no Environment"
answer_repo_view PRIVATE ADMIN
passes_no_environment
run_report --apply
expect_exit 0
grep -qF environments "$stubs/calls.log" && fail "expected no Environment call, got: $(cat "$stubs/calls.log")"
expect_line n/a "Environment release: not applicable in a private repo"

new_case "--apply changes nothing it lacks admin access for"
answer_repo_view PUBLIC WRITE
not_found "api repos/acme/widget/environments/release"
run_with_stdin "a-token" --apply
expect_exit 1
expect_no_writes
expect_line skipped "Environment release: needs admin access to acme/widget to change"
expect_line unknown "Actions may create and approve pull requests: needs admin access"
expect_line unknown "secret VERSION_PR_TOKEN: needs admin access"

readonly SECRET_SET="secret set VERSION_PR_TOKEN --repo acme/widget"

new_case "--apply saves the token on stdin as VERSION_PR_TOKEN, never showing it"
not_found "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN"
answer_input gh "$SECRET_SET" "s3cret-token" <<< ''
then_answer gh "$(input_key "$SECRET_SET" "s3cret-token")" "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN" \
  <<< '{"name":"VERSION_PR_TOKEN"}'
run_with_stdin $'s3cret-token\n' --apply
expect_exit 0
expect_call "gh $SECRET_SET <<< s3cret-token"
expect_line applied "secret VERSION_PR_TOKEN"
expect_line ok "secret VERSION_PR_TOKEN"
grep -qF s3cret-token <<< "$output" && fail "expected the token nowhere in the output"

new_case "--apply saves no token when the release caller passes no version-pr-token"
passes_no_version_pr_token
run_with_stdin "a-token" --apply
expect_exit 0
expect_no_writes
expect_line n/a "secret VERSION_PR_TOKEN"

new_case "--apply without a token on stdin saves no secret and reports it missing"
not_found "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN"
run_report --apply
expect_exit 1
expect_no_writes
expect_line skipped "secret VERSION_PR_TOKEN: no token on stdin"
expect_line missing "secret VERSION_PR_TOKEN"

new_case "--apply on a complete setup changes nothing"
run_with_stdin "another-token" --apply
expect_exit 0
expect_no_writes
expect_no_line applied ""

new_case "--apply makes every GitHub step of an empty public repo, and a second --apply writes nothing"
answer gh "api repos/acme/widget/actions/permissions/workflow" \
  <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}'
body='{"default_workflow_permissions":"read","can_approve_pull_request_reviews":true}'
answer_input gh "$PERMISSIONS_PUT" "$body" <<< ''
then_answer gh "$(input_key "$PERMISSIONS_PUT" "$body")" "api repos/acme/widget/actions/permissions/workflow" <<< "$body"
not_found "api repos/acme/widget/environments/release"
answer gh "api user" <<< '{"login":"me","id":42}'
body='{"prevent_self_review":false,"reviewers":[{"type":"User","id":42}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}'
answer_input gh "$ENVIRONMENT_PUT" "$body" <<< '{"name":"release"}'
then_answer gh "$(input_key "$ENVIRONMENT_PUT" "$body")" "api repos/acme/widget/environments/release" << 'EOF'
{"name":"release","protection_rules":[{"type":"required_reviewers","prevent_self_review":false,"reviewers":[{"type":"User","reviewer":{"login":"me","id":42}}]}],
 "deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}
EOF
answer gh "$POLICIES" <<< '{"total_count":0,"branch_policies":[]}'
answer_policy_post main main
answer_policy_post "release/*" main "release/*"
answer_policy_post next main "release/*" next
not_found "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN"
answer_input gh "$SECRET_SET" "a-token" <<< ''
then_answer gh "$(input_key "$SECRET_SET" "a-token")" "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN" \
  <<< '{"name":"VERSION_PR_TOKEN"}'
run_with_stdin "a-token" --apply
expect_exit 0
(( $(grep -cE -- ' -X |^gh secret set ' "$stubs/calls.log") == 6 )) || fail "expected 6 write calls, got: $(cat "$stubs/calls.log")"
: > "$stubs/calls.log"
run_with_stdin "a-token" --apply
expect_exit 0
expect_no_writes
expect_no_line applied ""

new_case "a failed write stops --apply, naming the call"
answer gh "api repos/acme/widget/actions/permissions/workflow" \
  <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}'
answer_input gh "$PERMISSIONS_PUT" '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":true}' 1 \
  "gh: Resource not accessible by integration (HTTP 403)" <<< '{"message":"Resource not accessible by integration","status":"403"}'
run_report --apply
expect_exit 2
expect_text "PUT repos/acme/widget/actions/permissions/workflow failed: gh: Resource not accessible by integration (HTTP 403)"
expect_text "expected it to let Actions create and approve pull requests"

new_case "--apply prints the line that adds a public repo's Trusted Publisher with the Environment release, running no npm trust"
answer npm "$PUBLISHER_FIELD" <<< ''
run_report --apply
expect_exit 1
expect_text "  $PUBLIC_TRUST"
grep -qF "npm trust" "$stubs/calls.log" && fail "expected no npm trust call, got: $(cat "$stubs/calls.log")"

new_case "--apply prints the line that adds a private repo's Trusted Publisher without an Environment"
answer_repo_view PRIVATE ADMIN
passes_no_environment
answer npm "$PUBLISHER_FIELD" <<< ''
run_report --apply
expect_exit 1
expect_text "  $PRIVATE_TRUST"

new_case "--apply stops at a never-published package with its first-publish commands"
echo '{"baseBranch":"main","access":"public"}' > "$repo/.changeset/config.json"
npm_error E404 "Not Found" | answer npm "$PUBLISHER_FIELD" 1
run_report --apply
expect_exit 1
grep -qF "npm trust" "$stubs/calls.log" && fail "expected no npm trust call, got: $(cat "$stubs/calls.log")"
expect_line stopped "@acme/widget: never published"
expect_text "npm login"
expect_text "pnpm install && pnpm run --if-present build"
expect_text "cd packages/widget && pnpm publish --access public"
expect_text "then run this again"
expect_no_line ok ""

if (( failures == 0 )); then
  echo "setup-consumer: $case_count cases passed"
else
  echo "setup-consumer: $failures failed checks"
  exit 1
fi
