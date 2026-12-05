#!/usr/bin/env bash
# Tests setup-consumer.sh through its CLI, with gh, npm and pnpm replaced by stubs that answer canned output.
set -uo pipefail

script="$(cd "$(dirname "$0")" && pwd)/setup-consumer.sh"
readonly script
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
current=""

stub_key() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'
}

write_stub() {
  cat > "$bin/$1" << 'EOF'
#!/usr/bin/env bash
name=$(basename "$0")
printf '%s %s\n' "$name" "$*" >> "$STUB_DIR/calls.log"
answer="$STUB_DIR/$name/$(printf '%s' "$*" | tr -c 'A-Za-z0-9' '_')"
if [[ ! -f "$answer.code" ]]; then
  echo "stub $name: no answer for: $*" >&2
  exit 99
fi
cat "$answer.out"
cat "$answer.err" >&2
exit "$(cat "$answer.code")"
EOF
  chmod +x "$bin/$1"
}

# Starts a case: a Consumer checkout of acme/widget whose setup is complete, as a public repo.
new_case() {
  current=$1
  local dir="$work/case$((++case_count))"
  repo="$dir/repo"
  stubs="$dir/stubs"
  bin="$dir/bin"
  mkdir -p "$repo/.github/workflows" "$stubs/gh" "$stubs/npm" "$stubs/pnpm" "$bin"
  : > "$stubs/calls.log"
  write_stub gh
  write_stub npm
  write_stub pnpm
  git init -q "$repo"
  git -C "$repo" remote add origin https://github.com/acme/widget.git
  cat > "$repo/.github/workflows/check.yml" << 'EOF'
jobs:
  check-package:
    uses: duyquangnvx/workflows/.github/workflows/check-package.yml@v1
EOF
  cat > "$repo/.github/workflows/release.yml" << 'EOF'
jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
EOF
  answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" \
    <<< '{"nameWithOwner":"acme/widget","visibility":"PUBLIC","viewerPermission":"ADMIN"}'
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
  answer npm "view @acme/widget name --json --force" <<< '"@acme/widget"'
  answer npm "trust list @acme/widget --json --force" << 'EOF'
{
  "type": "github",
  "id": "a1",
  "file": "release.yml",
  "repository": "acme/widget",
  "environment": "release",
  "permissions": [
    "createPackage"
  ]
}
EOF
}

# answer <command> <args> [exit code] [stderr]: the stub prints stdin's content when called with exactly <args>.
answer() {
  local file
  file="$stubs/$1/$(stub_key "$2")"
  cat > "$file.out"
  printf '%s' "${3:-0}" > "$file.code"
  printf '%s' "${4:-}" > "$file.err"
}

not_found() {
  answer gh "$1" 1 "gh: Not Found (HTTP 404)" \
    <<< '{"message":"Not Found","documentation_url":"https://docs.github.com/rest","status":"404"}'
}

run_report() {
  output=$(cd "$repo" && PATH="$bin:$PATH" STUB_DIR="$stubs" bash "$script" "$@" 2>&1)
  status=$?
}

fail() {
  echo "FAIL [$current]: $1"
  local line
  while IFS= read -r line; do
    echo "    | $line"
  done <<< "$output"
  failures=$((failures + 1))
}

expect_exit() {
  (( status == $1 )) || fail "expected exit $1, got $status"
}

# expect_line <status> <text>: a report line has that status and contains the text.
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
answer npm "trust list @acme/widget --json --force" \
  <<< '{"type":"github","file":"publish.yml","repository":"acme/widget","environment":"release"}'
run_report --workflow publish.yml
expect_exit 0
expect_line ok "release caller: .github/workflows/publish.yml"

new_case "--workflow takes only a file name ending in .yml or .yaml"
run_report --workflow .github/workflows/release.yml
expect_exit 2
expect_text "--workflow expects"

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
expect_line missing "Environment release: no deployment branch policy for next"

new_case "the Trunk comes from the Changesets baseBranch"
mkdir "$repo/.changeset"
echo '{"baseBranch":"develop"}' > "$repo/.changeset/config.json"
run_report
expect_exit 1
expect_line missing "no deployment branch policy for develop"
expect_no_line missing "for main"

new_case "a private repo is not asked for an Environment, nor its Trusted Publisher for one"
answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" \
  <<< '{"nameWithOwner":"acme/widget","visibility":"PRIVATE","viewerPermission":"ADMIN"}'
answer npm "trust list @acme/widget --json --force" \
  <<< '{"type":"github","file":"release.yml","repository":"acme/widget","permissions":["createPackage"]}'
rm "$stubs/gh/$(stub_key "api repos/acme/widget/environments/release").code"
run_report
expect_exit 0
expect_line ok "Environment release: not needed in a private repo"

new_case "a repo without the secret VERSION_PR_TOKEN is missing it"
not_found "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN"
run_report
expect_exit 1
expect_line missing "secret VERSION_PR_TOKEN"

new_case "settings only an admin can read are unknown to anyone else"
answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" \
  <<< '{"nameWithOwner":"acme/widget","visibility":"PUBLIC","viewerPermission":"WRITE"}'
rm "$stubs/gh/$(stub_key "api repos/acme/widget/actions/permissions/workflow").code"
rm "$stubs/gh/$(stub_key "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN").code"
run_report
expect_exit 3
expect_line unknown "Actions may create and approve pull requests: needs admin access"
expect_line unknown "secret VERSION_PR_TOKEN: needs admin access"

new_case "an origin that is not a GitHub repository gh can read stops the report"
answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" 1 \
  "GraphQL: Could not resolve to a Repository with the name 'acme/widget'." <<< ''
run_report
expect_exit 2
expect_text "Could not resolve to a Repository"

npm_error() {
  printf '{\n  "error": {\n    "code": "%s",\n    "summary": "%s",\n    "detail": ""\n  }\n}\n' "$1" "$2"
}

new_case "a package that was never published is missing its first publish"
npm_error E404 "Not Found - GET https://registry.npmjs.org/@acme%2fwidget - Not found" \
  | answer npm "view @acme/widget name --json --force" 1
run_report
expect_exit 1
expect_line missing "@acme/widget: never published"
expect_line missing "packages/widget"
expect_no_line ok "root"
expect_no_line missing "root"

new_case "a published package without Trusted Publishers is missing one"
answer npm "trust list @acme/widget --json --force" <<< ''
run_report
expect_exit 1
expect_line missing "@acme/widget: no Trusted Publisher for acme/widget, release.yml, Environment release"

new_case "Trusted Publishers naming another repo, workflow, Environment or only stage publish do not count"
answer npm "trust list @acme/widget --json --force" << 'EOF'
{
  "type": "github",
  "id": "a1",
  "file": "release.yml",
  "repository": "acme/other",
  "environment": "release"
}
{
  "type": "github",
  "id": "a2",
  "file": "ci.yml",
  "repository": "acme/widget",
  "environment": "release"
}
{
  "type": "github",
  "id": "a3",
  "file": "release.yml",
  "repository": "acme/widget"
}
{
  "type": "github",
  "id": "a4",
  "file": "release.yml",
  "repository": "acme/widget",
  "environment": "release",
  "permissions": [
    "createStagedPackage"
  ]
}
EOF
run_report
expect_exit 1
expect_line missing "@acme/widget: no Trusted Publisher for acme/widget, release.yml, Environment release"
expect_line missing "found: acme/other release.yml release; acme/widget ci.yml release; acme/widget release.yml (no Environment); acme/widget release.yml release (stage publish only)"

new_case "a Trusted Publisher read without an npm login is unknown"
npm_error E401 "401 Unauthorized - GET https://registry.npmjs.org/-/package/@acme%2fwidget/trust" \
  | answer npm "trust list @acme/widget --json --force" 1
run_report
expect_exit 3
expect_line unknown "@acme/widget: Trusted Publisher unknown: needs npm login"

new_case "a Trusted Publisher read that wants a one-time password is unknown"
npm_error EOTP "This operation requires a one-time password from your authenticator." \
  | answer npm "trust list @acme/widget --json --force" 1
run_report
expect_exit 3
expect_line unknown "@acme/widget: Trusted Publisher unknown: needs an npm one-time password"

new_case "a workspace pnpm cannot list leaves its packages unknown"
answer pnpm "-r ls --depth -1 --json" 1 "ERR_PNPM_NO_PKG_MANIFEST No package.json found" <<< ''
run_report
expect_exit 3
expect_line unknown "Publishable packages: pnpm -r ls failed: ERR_PNPM_NO_PKG_MANIFEST"

new_case "the report only reads"
run_report
if grep -vE '^(gh repo view [^ ]+ --json [a-zA-Z,]+|gh api [^ ]+|npm view [^ ]+ name --json --force|npm trust list [^ ]+ --json --force|pnpm -r ls --depth -1 --json)$' "$stubs/calls.log" | grep -q .; then
  fail "expected only reads, got: $(cat "$stubs/calls.log")"
fi

new_case "an empty public repo is missing every step"
rm "$repo/.github/workflows/check.yml" "$repo/.github/workflows/release.yml"
answer gh "api repos/acme/widget/actions/permissions/workflow" \
  <<< '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":false}'
not_found "api repos/acme/widget/environments/release"
not_found "api repos/acme/widget/actions/secrets/VERSION_PR_TOKEN"
npm_error E404 "Not Found" | answer npm "view @acme/widget name --json --force" 1
run_report
expect_exit 1
expect_no_line ok ""
expect_no_line unknown ""
(( $(grep -c '^missing ' <<< "$output") == 6 )) || fail "expected 6 missing steps"

if (( failures == 0 )); then
  echo "setup-consumer: $case_count cases passed"
else
  echo "setup-consumer: $failures failed checks"
  exit 1
fi
