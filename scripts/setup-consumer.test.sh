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

# A call whose arguments contain "--input -", or that is "secret set", reads stdin, which joins its key as a checksum.
# After answering, a call with a .then file replaces the answer named there, as the server's state would change.
write_stub() {
  cat > "$bin/$1" << 'EOF'
#!/usr/bin/env bash
name=$(basename "$0")
key=$(printf '%s' "$*" | tr -c 'A-Za-z0-9' '_')
if [[ " $* " == *" --input - "* || "$*" == "secret set "* ]]; then
  input=$(cat)
  printf '%s %s <<< %s\n' "$name" "$*" "$input" >> "$STUB_DIR/calls.log"
  key+="__$(printf '%s' "$input" | cksum | cut -d' ' -f1)"
else
  printf '%s %s\n' "$name" "$*" >> "$STUB_DIR/calls.log"
fi
answer="$STUB_DIR/$name/$key"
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

# input_key <args> <input>: the key of a call that reads <input> on stdin.
input_key() {
  printf '%s__%s' "$(stub_key "$1")" "$(printf '%s' "$2" | cksum | cut -d' ' -f1)"
}

# answer_input <command> <args> <input> [exit code] [stderr]: like answer, for a call that reads exactly <input> on stdin.
answer_input() {
  local file
  file="$stubs/$1/$(input_key "$2" "$3")"
  cat > "$file.out"
  printf '%s' "${4:-0}" > "$file.code"
  printf '%s' "${5:-}" > "$file.err"
}

# then_answer <command> <key> <read args>: once the call with that key answers, the read answers stdin's content.
then_answer() {
  local file="$stubs/$1/$2"
  stub_key "$3" > "$file.then"
  cat > "$file.then.out"
}

not_found() {
  answer gh "$1" 1 "gh: Not Found (HTTP 404)" \
    <<< '{"message":"Not Found","documentation_url":"https://docs.github.com/rest","status":"404"}'
}

run_report() {
  output=$(cd "$repo" && PATH="$bin:$PATH" STUB_DIR="$stubs" bash "$script" "$@" 2>&1 < /dev/null)
  status=$?
}

# run_with_stdin <stdin> <args>...: runs the script with <stdin> as its standard input.
run_with_stdin() {
  local input=$1
  shift
  output=$(cd "$repo" && printf '%s' "$input" | PATH="$bin:$PATH" STUB_DIR="$stubs" bash "$script" "$@" 2>&1)
  status=$?
}

expect_no_writes() {
  local writes
  writes=$(grep -E -- ' -X |^gh secret set |^npm trust github ' "$stubs/calls.log")
  [[ -z "$writes" ]] || fail "expected no write calls, got: $writes"
}

expect_call() {
  grep -qxF -- "$1" "$stubs/calls.log" || fail "expected the call: $1; got: $(cat "$stubs/calls.log")"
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

new_case "a published package without Trusted Publishers is missing one, which only --apply adds"
answer npm "trust list @acme/widget --json --force" <<< ''
run_report
expect_exit 1
expect_line missing "@acme/widget: no Trusted Publisher for acme/widget, release.yml, Environment release; run this with --apply"
expect_no_writes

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

# answer_policy_post <branch> <names...>: the POST adding <branch> succeeds, after which the policies are <names...>.
answer_policy_post() {
  local branch=$1 list="" name
  shift
  for name in "$@"; do
    list+="${list:+,}{\"name\":\"$name\",\"type\":\"branch\"}"
  done
  answer gh "$(policy_post "$branch")" <<< "{\"name\":\"$branch\",\"type\":\"branch\"}"
  then_answer gh "$(stub_key "$(policy_post "$branch")")" "$POLICIES" <<< "{\"total_count\":$#,\"branch_policies\":[$list]}"
}

new_case "--apply creates the release Environment of a public repo, with you as reviewer and the release branches"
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
answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" \
  <<< '{"nameWithOwner":"acme/widget","visibility":"PRIVATE","viewerPermission":"ADMIN"}'
answer npm "trust list @acme/widget --json --force" \
  <<< '{"type":"github","file":"release.yml","repository":"acme/widget","permissions":["createPackage"]}'
run_report --apply
expect_exit 0
grep -qF environments "$stubs/calls.log" && fail "expected no Environment call, got: $(cat "$stubs/calls.log")"
expect_line ok "Environment release: not needed in a private repo"

new_case "--apply changes nothing it lacks admin access for"
answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" \
  <<< '{"nameWithOwner":"acme/widget","visibility":"PUBLIC","viewerPermission":"WRITE"}'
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

readonly TRUST_LIST="trust list @acme/widget --json --force"
readonly PUBLIC_TRUST="trust github @acme/widget --file release.yml --repo acme/widget --env release --allow-publish --yes --json --force"
readonly PRIVATE_TRUST="trust github @acme/widget --file release.yml --repo acme/widget --allow-publish --yes --json --force"

new_case "--apply adds a public repo's Trusted Publisher with the Environment release, and a second --apply adds none"
answer npm "$TRUST_LIST" <<< ''
answer npm "$PUBLIC_TRUST" <<< '{"type":"github","file":"release.yml","repository":"acme/widget","environment":"release","permissions":["createPackage"]}'
then_answer npm "$(stub_key "$PUBLIC_TRUST")" "$TRUST_LIST" \
  <<< '{"type":"github","id":"b1","file":"release.yml","repository":"acme/widget","environment":"release","permissions":["createPackage"]}'
run_report --apply
expect_exit 0
expect_call "npm $PUBLIC_TRUST"
expect_line applied "@acme/widget: Trusted Publisher acme/widget, release.yml, Environment release"
expect_line ok "@acme/widget: Trusted Publisher acme/widget, release.yml, Environment release"
: > "$stubs/calls.log"
run_report --apply
expect_exit 0
expect_no_writes
expect_no_line applied ""

new_case "--apply adds a private repo's Trusted Publisher without an Environment"
answer gh "repo view https://github.com/acme/widget.git --json nameWithOwner,visibility,viewerPermission" \
  <<< '{"nameWithOwner":"acme/widget","visibility":"PRIVATE","viewerPermission":"ADMIN"}'
answer npm "$TRUST_LIST" <<< ''
answer npm "$PRIVATE_TRUST" <<< '{"type":"github","file":"release.yml","repository":"acme/widget","permissions":["createPackage"]}'
then_answer npm "$(stub_key "$PRIVATE_TRUST")" "$TRUST_LIST" \
  <<< '{"type":"github","id":"b1","file":"release.yml","repository":"acme/widget","permissions":["createPackage"]}'
run_report --apply
expect_exit 0
expect_call "npm $PRIVATE_TRUST"
expect_line ok "@acme/widget: Trusted Publisher acme/widget, release.yml, no Environment"

new_case "--apply stops at a never-published package with its first-publish commands, adding it no Trusted Publisher"
mkdir "$repo/.changeset"
echo '{"baseBranch":"main","access":"public"}' > "$repo/.changeset/config.json"
npm_error E404 "Not Found" | answer npm "view @acme/widget name --json --force" 1
run_report --apply
expect_exit 1
grep -qF "npm trust github" "$stubs/calls.log" && fail "expected no npm trust github call, got: $(cat "$stubs/calls.log")"
expect_line stopped "@acme/widget: never published"
expect_text "npm login"
expect_text "pnpm install && pnpm run --if-present build"
expect_text "cd packages/widget && pnpm publish --access public"
expect_text "then run this again with --apply"
expect_no_line ok ""

new_case "--apply without an npm login stops at the Trusted Publisher it cannot add"
answer npm "$TRUST_LIST" <<< ''
npm_error E401 "401 Unauthorized - POST https://registry.npmjs.org/-/package/@acme%2fwidget/trust" \
  | answer npm "$PUBLIC_TRUST" 1
run_report --apply
expect_exit 2
expect_text "npm ${PUBLIC_TRUST% --json --force} failed: needs npm login; run npm login, then this again"

new_case "--apply outside a terminal stops when npm wants a one-time password, asking you to run it in one"
answer npm "$TRUST_LIST" <<< ''
npm_error EOTP "This operation requires a one-time password from your authenticator." \
  | answer npm "$PUBLIC_TRUST" 1
run_report --apply
expect_exit 2
expect_text "needs an npm one-time password, which npm asks for only in a terminal; run this with --apply yourself, in a terminal"

if (( failures == 0 )); then
  echo "setup-consumer: $case_count cases passed"
else
  echo "setup-consumer: $failures failed checks"
  exit 1
fi
