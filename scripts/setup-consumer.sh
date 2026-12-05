#!/usr/bin/env bash
# Reports which steps of a Consumer's setup are missing, run from inside the Consumer's checkout; with --apply,
# first makes the missing GitHub settings and Trusted Publishers. See docs/setup.md.
set -uo pipefail

readonly WORKFLOWS_REPO="duyquangnvx/workflows"
readonly SETUP_DOC="https://github.com/$WORKFLOWS_REPO/blob/v1/docs/setup.md"
readonly APPLY_DOC="$SETUP_DOC#apply-the-missing-settings"
readonly DEFAULT_RELEASE_WORKFLOW="release.yml"
readonly EXIT_MISSING=1
readonly EXIT_ERROR=2
readonly EXIT_UNKNOWN=3
readonly NOT_FOUND=4
readonly ENVIRONMENT="release"
readonly SECRET="VERSION_PR_TOKEN"
readonly DEFAULT_TRUNK="main"
readonly RELEASE_BRANCHES=("release/*" "next")
# npm refuses every command in a project whose devEngines names another package manager, such as pnpm;
# --force makes that a warning and changes nothing else for npm view, npm trust list and npm trust github.
readonly NPM_FORCE=--force
readonly NPM_READ_FLAGS=(--json "$NPM_FORCE")

# Evaluates the JavaScript expression in argv[1] over stdin's JSON, bound to d. Prints a string as it is,
# an array one item per line, nothing for null or undefined, and any other value as JSON.
readonly JSON_PROGRAM='
const text = require("fs").readFileSync(0, "utf8");
let d;
try {
  d = JSON.parse(text);
} catch (error) {
  console.error("expected JSON, got: " + text.slice(0, 300));
  process.exit(1);
}
const value = new Function("d", "return (" + process.argv[1] + ")")(d);
const show = (x) => (typeof x === "string" ? x : JSON.stringify(x));
if (Array.isArray(value)) value.forEach((x) => console.log(show(x)));
else if (value !== null && value !== undefined) console.log(show(value));
'

# Prints "ok" when one of the Trusted Publishers on stdin names repository argv[1], workflow file argv[2] and
# Environment argv[3] (empty for none) and allows npm publish; otherwise "missing", a tab, and those found.
# npm trust list --json prints one JSON object per Trusted Publisher, one after another, not an array:
# https://github.com/npm/cli/blob/latest/lib/trust-cmd.js
readonly TRUST_PROGRAM='
const text = require("fs").readFileSync(0, "utf8");
const [repository, file, environment] = process.argv.slice(1);
const values = [];
let depth = 0, start = 0, inString = false, escaped = false;
for (let i = 0; i < text.length; i++) {
  const ch = text[i];
  if (inString) {
    if (escaped) escaped = false;
    else if (ch === "\\") escaped = true;
    else if (ch === "\"") inString = false;
  } else if (ch === "\"") inString = true;
  else if (ch === "{" || ch === "[") {
    if (depth++ === 0) start = i;
  } else if (ch === "}" || ch === "]") {
    if (--depth === 0) values.push(JSON.parse(text.slice(start, i + 1)));
  } else if (depth === 0 && ch.trim() !== "") {
    console.error("expected JSON objects from npm trust list, got: " + text.slice(0, 300));
    process.exit(1);
  }
}
const publishers = values.flat();
const publishes = (p) => !Array.isArray(p.permissions) || p.permissions.includes("createPackage");
const describe = (p) => p.type !== "github"
  ? p.type + " " + p.id
  : [p.repository, p.file, p.environment || "(no Environment)"].join(" ") + (publishes(p) ? "" : " (stage publish only)");
const match = publishers.some((p) => p.type === "github" && p.repository === repository && p.file === file
  && (p.environment || "") === environment && publishes(p));
console.log(match ? "ok" : "missing\t" + publishers.map(describe).join("; "));
'

missing_count=0
unknown_count=0
release_workflow=$DEFAULT_RELEASE_WORKFLOW
scratch=""
repo=""
visibility=""
permission=""
trunk=$DEFAULT_TRUNK
body=""
failure=""
apply=false
token=""
probing=false
last_status=""
packages=""
never_published=false
access=""

usage() {
  cat << EOF
Usage: setup-consumer.sh [--apply] [--workflow <file>]

Reports each step of this Consumer's setup as ok, missing or unknown, changing nothing unless --apply.
Run it from inside the Consumer's checkout; it reads origin, the GitHub repository and npm.

  --apply            first make the missing GitHub settings and Trusted Publishers, then report;
                     a package never published stops it with the commands that publish it
  --workflow <file>  the caller workflow that calls release.yml, in .github/workflows/
                     (default: $DEFAULT_RELEASE_WORKFLOW); its Trusted Publishers must name it

Exit status: 0 when every step is ok, $EXIT_MISSING while a step is missing,
$EXIT_UNKNOWN when none is missing but some could not be read, $EXIT_ERROR when it cannot run, such as on a usage error or without origin.
EOF
}

die() {
  echo "setup-consumer: $1" >&2
  exit "$EXIT_ERROR"
}

# Records the step's status as last_status; prints and counts it unless probing.
report() {
  local status=$1 text=$2
  last_status=$status
  [[ "$probing" == true ]] && return
  case $status in
    missing) missing_count=$((missing_count + 1)) ;;
    unknown) unknown_count=$((unknown_count + 1)) ;;
  esac
  printf '%-8s %s\n' "$status" "$text"
}

json() {
  node -e "$JSON_PROGRAM" "$1"
}

# Sets body to the response of GET <path>. Returns NOT_FOUND on a 404, and 1 with failure set on any other error.
api_get() {
  body=$(gh api "$1" 2> "$scratch/stderr") && return 0
  if [[ $(json 'd.status' <<< "$body" 2> /dev/null) == 404 ]]; then
    return "$NOT_FOUND"
  fi
  failure="GET $1 failed: $(stderr_line)"
  return 1
}

# api_write <method> <path> <expected> [gh api arguments...]: sends the request, stopping the script when it fails.
api_write() {
  local method=$1 path=$2 expected=$3
  shift 3
  gh api -X "$method" "$path" "$@" > /dev/null 2> "$scratch/stderr" \
    || die "$method $path failed: $(stderr_line); expected it to $expected"
}

applied() {
  printf '%-8s %s\n' applied "$1"
}

load_repo() {
  local origin view
  origin=$(git remote get-url origin 2> /dev/null) || die "expected a remote named origin, the Consumer's GitHub repository"
  view=$(gh repo view "$origin" --json nameWithOwner,visibility,viewerPermission 2> "$scratch/stderr") \
    || die "expected origin ($origin) to be a GitHub repository gh can read: $(stderr_line)"
  repo=$(json 'd.nameWithOwner' <<< "$view")
  visibility=$(json 'd.visibility' <<< "$view")
  permission=$(json 'd.viewerPermission' <<< "$view")
  [[ "$repo" =~ ^[^/]+/[^/]+$ && "$visibility" =~ ^(PUBLIC|PRIVATE|INTERNAL)$ ]] \
    || die "expected gh repo view to give owner/name and a visibility, got: $view"
}

load_changesets_config() {
  [[ -f .changeset/config.json ]] || return 0
  trunk=$(json "typeof d.baseBranch === 'string' && d.baseBranch !== '' ? d.baseBranch : '$DEFAULT_TRUNK'" < .changeset/config.json) \
    || die "expected .changeset/config.json to be JSON"
  access=$(json 'd.access' < .changeset/config.json)
}

# Lists the workflow files under .github/workflows that call the given reusable workflow of this repo.
callers_of() {
  local workflow=$1 file
  for file in .github/workflows/*.yml .github/workflows/*.yaml; do
    [[ -f "$file" ]] || continue
    if grep -qE "uses:[[:space:]]*[\"']?$WORKFLOWS_REPO/\.github/workflows/${workflow//./\\.}@" "$file"; then
      echo "$file"
    fi
  done
}

check_check_package_caller() {
  local callers
  callers=$(callers_of check-package.yml)
  if [[ -n "$callers" ]]; then
    report ok "check-package caller: ${callers//$'\n'/, }"
  else
    report missing "check-package caller: no workflow in .github/workflows calls $WORKFLOWS_REPO/.github/workflows/check-package.yml; add it ($SETUP_DOC#2-check-packages-on-pull-requests)"
  fi
}

check_release_caller() {
  local file=".github/workflows/$release_workflow" callers
  callers=$(callers_of release.yml)
  if grep -qxF "$file" <<< "$callers"; then
    report ok "release caller: $file"
  elif [[ -n "$callers" ]]; then
    report missing "release caller: $file does not call $WORKFLOWS_REPO/.github/workflows/release.yml, but ${callers//$'\n'/, } does; pass --workflow ${callers##*/} if that is the release caller"
  else
    report missing "release caller: $file does not call $WORKFLOWS_REPO/.github/workflows/release.yml; add it ($SETUP_DOC#5-release-on-push)"
  fi
}

apply_actions_approve_prs() {
  local current
  api_get "repos/$repo/actions/permissions/workflow" || die "${failure:-GET repos/$repo/actions/permissions/workflow found nothing}"
  current=$(json 'JSON.stringify({default_workflow_permissions: d.default_workflow_permissions, can_approve_pull_request_reviews: true})' <<< "$body")
  api_write PUT "repos/$repo/actions/permissions/workflow" "let Actions create and approve pull requests" --input - <<< "$current"
  applied "Actions may create and approve pull requests"
}

check_actions_approve_prs() {
  local step="Actions may create and approve pull requests" value
  if [[ "$permission" != ADMIN ]]; then
    report unknown "$step: needs admin access to $repo to read"
    return
  fi
  if ! api_get "repos/$repo/actions/permissions/workflow"; then
    report unknown "$step: ${failure:-not readable}"
    return
  fi
  value=$(json 'd.can_approve_pull_request_reviews' <<< "$body")
  case $value in
    true) report ok "$step" ;;
    false) report missing "$step: run this with --apply ($APPLY_DOC)" ;;
    *) report unknown "$step: expected can_approve_pull_request_reviews to be true or false, got '$value'" ;;
  esac
}

# join <separator> <item>...: prints the items with the separator between them.
join() {
  local separator=$1 result=$2
  shift 2
  local item
  for item in "$@"; do
    result+="$separator$item"
  done
  printf '%s' "$result"
}

check_environment() {
  local step="Environment $ENVIRONMENT" branches=("$trunk" "${RELEASE_BRANCHES[@]}") problems=() absent=()
  local reviewers policy names branch rc listed
  if [[ "$visibility" != PUBLIC ]]; then
    report ok "$step: not needed in a ${visibility,,} repo"
    return
  fi
  listed=$(join ", " "${branches[@]}")
  api_get "repos/$repo/environments/$ENVIRONMENT"
  rc=$?
  if (( rc == NOT_FOUND )); then
    report missing "$step: does not exist; run this with --apply to create it with you as required reviewer and deployment branches $listed ($APPLY_DOC)"
    return
  elif (( rc != 0 )); then
    report unknown "$step: $failure"
    return
  fi
  reviewers=$(json '(d.protection_rules || []).filter((r) => r.type === "required_reviewers" && (r.reviewers || []).length > 0).length' <<< "$body")
  (( reviewers > 0 )) || problems+=("no required reviewer")
  policy=$(json 'd.deployment_branch_policy == null ? "all" : d.deployment_branch_policy.custom_branch_policies ? "custom" : "protected"' <<< "$body")
  case $policy in
    all) problems+=("allows every branch, not only $listed") ;;
    protected) problems+=("allows protected branches, not the branch policies $listed") ;;
    custom)
      if ! api_get "repos/$repo/environments/$ENVIRONMENT/deployment-branch-policies?per_page=100"; then
        report unknown "$step: ${failure:-its deployment branch policies are not readable}"
        return
      fi
      names=$(json '(d.branch_policies || []).filter((p) => (p.type || "branch") === "branch").map((p) => p.name)' <<< "$body")
      for branch in "${branches[@]}"; do
        grep -qxF -- "$branch" <<< "$names" || absent+=("$branch")
      done
      (( ${#absent[@]} == 0 )) || problems+=("no deployment branch policy for $(join ", " "${absent[@]}")")
      ;;
  esac
  if (( ${#problems[@]} == 0 )); then
    report ok "$step: required reviewer, deployment branches $listed"
  else
    report missing "$step: $(join "; " "${problems[@]}"); run this with --apply ($APPLY_DOC)"
  fi
}

# Prints the PUT body that gives the Environment on stdin (null when it does not exist) a required reviewer and
# deployment branch policies, keeping its reviewers, wait timer and admin bypass; reviewer argv[1] joins only when
# it has none. Prints nothing when the Environment needs no PUT.
readonly ENVIRONMENT_PROGRAM='
const text = require("fs").readFileSync(0, "utf8");
const d = JSON.parse(text);
const rules = (d && d.protection_rules) || [];
const reviewerRule = rules.find((r) => r.type === "required_reviewers");
const reviewers = ((reviewerRule && reviewerRule.reviewers) || []).map((r) => ({ type: r.type, id: r.reviewer.id }));
const wait = rules.find((r) => r.type === "wait_timer");
const custom = d && d.deployment_branch_policy && d.deployment_branch_policy.custom_branch_policies;
if (d && reviewers.length > 0 && custom) process.exit(0);
const me = process.argv[1];
if (reviewers.length === 0 && !me) {
  console.log("needs-reviewer");
  process.exit(0);
}
console.log(JSON.stringify({
  ...(wait ? { wait_timer: wait.wait_timer } : {}),
  ...(d && typeof d.can_admins_bypass === "boolean" ? { can_admins_bypass: d.can_admins_bypass } : {}),
  prevent_self_review: reviewers.length > 0 ? Boolean(reviewerRule.prevent_self_review) : false,
  reviewers: reviewers.length > 0 ? reviewers : [{ type: "User", id: Number(me) }],
  deployment_branch_policy: { protected_branches: false, custom_branch_policies: true },
}));
'

# Prints the user gh is logged in as, by numeric id.
viewer_id() {
  local id
  api_get user || die "${failure:-GET user found nothing}"
  id=$(json 'd.id' <<< "$body")
  [[ "$id" =~ ^[0-9]+$ ]] || die "expected GET user to give a numeric id, got: $body"
  printf '%s' "$id"
}

apply_environment() {
  local step="Environment $ENVIRONMENT" path="repos/$repo/environments/$ENVIRONMENT" current="null" put rc names branch me
  if [[ "$permission" != ADMIN ]]; then
    printf '%-8s %s\n' skipped "$step: needs admin access to $repo to change"
    return
  fi
  api_get "$path"
  rc=$?
  if (( rc == 0 )); then
    current=$body
  elif (( rc != NOT_FOUND )); then
    die "$failure"
  fi
  put=$(node -e "$ENVIRONMENT_PROGRAM" <<< "$current") || die "expected GET $path to give JSON, got: $current"
  if [[ "$put" == needs-reviewer ]]; then
    me=$(viewer_id) || exit "$EXIT_ERROR"
    put=$(node -e "$ENVIRONMENT_PROGRAM" "$me" <<< "$current") || die "expected GET $path to give JSON, got: $current"
  fi
  if [[ -n "$put" ]]; then
    api_write PUT "$path" "make $step with a required reviewer and deployment branch policies" --input - <<< "$put"
  fi
  api_get "$path/deployment-branch-policies?per_page=100" || die "${failure:-GET $path/deployment-branch-policies found nothing}"
  names=$(json '(d.branch_policies || []).filter((p) => (p.type || "branch") === "branch").map((p) => p.name)' <<< "$body")
  for branch in "$trunk" "${RELEASE_BRANCHES[@]}"; do
    grep -qxF -- "$branch" <<< "$names" && continue
    api_write POST "$path/deployment-branch-policies" "allow $branch to deploy to $step" -f "name=$branch" -f type=branch
  done
  applied "$step: required reviewer, deployment branches $(join ", " "$trunk" "${RELEASE_BRANCHES[@]}")"
}

check_version_pr_token() {
  local step="secret $SECRET" rc
  if [[ "$permission" != ADMIN ]]; then
    report unknown "$step: needs admin access to $repo to read"
    return
  fi
  api_get "repos/$repo/actions/secrets/$SECRET"
  rc=$?
  if (( rc == 0 )); then
    report ok "$step"
  elif (( rc == NOT_FOUND )); then
    report missing "$step: make the token version-pr-token describes and pass it on stdin to --apply ($APPLY_DOC)"
  else
    report unknown "$step: $failure"
  fi
}

apply_version_pr_token() {
  local step="secret $SECRET"
  if [[ -z "$token" ]]; then
    printf '%-8s %s\n' skipped "$step: no token on stdin"
    return
  fi
  printf '%s' "$token" | gh secret set "$SECRET" --repo "$repo" > /dev/null 2> "$scratch/stderr" \
    || die "gh secret set $SECRET --repo $repo failed: $(stderr_line); expected it to save the token from stdin as $step"
  applied "$step"
}

stderr_line() {
  tr '\n' ' ' < "$scratch/stderr"
}

npm_error_code() {
  json 'd.error && d.error.code' <<< "$1" 2> /dev/null
}

npm_error_summary() {
  json 'd.error && d.error.summary' <<< "$1" 2> /dev/null || tr '\n' ' ' <<< "$1"
}

# Prints the Trusted Publisher every Publishable package needs, as the report names it.
wanted_publisher() {
  if [[ "$visibility" == PUBLIC ]]; then
    printf '%s' "$repo, $release_workflow, Environment $ENVIRONMENT"
  else
    printf '%s' "$repo, $release_workflow, no Environment"
  fi
}

check_package_publisher() {
  local name=$1 path=$2 out environment="" want verdict found
  never_published=false
  if ! out=$(npm view "$name" name "${NPM_READ_FLAGS[@]}" 2> /dev/null); then
    if [[ $(npm_error_code "$out") == E404 ]]; then
      never_published=true
      report missing "$name: never published, so it cannot take a Trusted Publisher; publish its first version by hand from $path, then run this with --apply ($APPLY_DOC)"
    else
      report unknown "$name: npm view failed: $(npm_error_summary "$out")"
    fi
    return
  fi
  [[ "$visibility" != PUBLIC ]] || environment=$ENVIRONMENT
  want=$(wanted_publisher)
  if ! out=$(npm trust list "$name" "${NPM_READ_FLAGS[@]}" 2> /dev/null); then
    case $(npm_error_code "$out") in
      E401) report unknown "$name: Trusted Publisher unknown: needs npm login; run npm login, then this again" ;;
      EOTP) report unknown "$name: Trusted Publisher unknown: needs an npm one-time password; run npm trust list $name yourself and look for $want" ;;
      *) report unknown "$name: Trusted Publisher unknown: npm trust list failed: $(npm_error_summary "$out")" ;;
    esac
    return
  fi
  if ! verdict=$(node -e "$TRUST_PROGRAM" "$repo" "$release_workflow" "$environment" <<< "$out" 2> "$scratch/stderr"); then
    report unknown "$name: Trusted Publisher unknown: $(stderr_line)"
    return
  fi
  if [[ "$verdict" == ok ]]; then
    report ok "$name: Trusted Publisher $want"
  else
    found=${verdict#missing$'\t'}
    report missing "$name: no Trusted Publisher for $want${found:+ (found: $found)}; run this with --apply ($APPLY_DOC)"
  fi
}

# Sets packages to each Publishable package's name, a tab and its directory, one per line. Returns 1 with failure set
# when pnpm cannot list them.
load_packages() {
  local listing
  if ! listing=$(pnpm -r ls --depth -1 --json 2> "$scratch/stderr"); then
    failure="pnpm -r ls failed: $(stderr_line)"
    return 1
  fi
  packages=$(json 'd.filter((p) => !p.private).map((p) => p.name + "\t" + (require("path").relative(process.cwd(), p.path).split(require("path").sep).join("/") || "the repository root"))' <<< "$listing" 2> "$scratch/stderr") \
    || { failure="pnpm -r ls: $(stderr_line)"; return 1; }
}

# True when stdout is a terminal and one can be read, so npm can ask for a one-time password: npm asks only when its
# stdin and stdout are both terminals.
in_terminal() {
  [[ -t 1 ]] && { : < /dev/tty; } 2> /dev/null
}

apply_package_publisher() {
  local name=$1 args=(trust github "$1" --file "$release_workflow" --repo "$repo") out reason
  [[ "$visibility" != PUBLIC ]] || args+=(--env "$ENVIRONMENT")
  args+=(--allow-publish --yes)
  if in_terminal; then
    npm "${args[@]}" "$NPM_FORCE" < /dev/tty \
      || die "npm ${args[*]} failed, as npm says above; expected it to add the Trusted Publisher $(wanted_publisher)"
  elif ! out=$(npm "${args[@]}" "${NPM_READ_FLAGS[@]}" 2> /dev/null < /dev/null); then
    case $(npm_error_code "$out") in
      E401) reason="needs npm login; run npm login, then this again" ;;
      EOTP) reason="needs an npm one-time password, which npm asks for only in a terminal; run this with --apply yourself, in a terminal" ;;
      *) reason="$(npm_error_summary "$out"); expected it to add the Trusted Publisher $(wanted_publisher)" ;;
    esac
    die "npm ${args[*]} failed: $reason"
  fi
  applied "$name: Trusted Publisher $(wanted_publisher)"
}

# Prints the commands that publish a package's first version from directory argv[1], as the Release's publish job
# would: built by the root build script, and public when the Changesets config says so.
first_publish_commands() {
  local path=$1 publish="pnpm publish"
  [[ "$access" != public ]] || publish+=" --access public"
  [[ "$path" == "the repository root" ]] || publish="cd $path && $publish"
  printf '  %s\n' "npm login" "pnpm install && pnpm run --if-present build" "$publish"
}

# Adds the Trusted Publisher each published package lacks; then stops the script when a package was never published,
# printing the commands that publish it.
apply_package_publishers() {
  local name path unpublished=()
  load_packages || return 0
  [[ -n "$packages" ]] || return 0
  while IFS=$'\t' read -r name path; do
    probing=true
    check_package_publisher "$name" "$path"
    probing=false
    [[ "$last_status" == missing ]] || continue
    if [[ "$never_published" == true ]]; then
      unpublished+=("$name"$'\t'"$path")
    else
      apply_package_publisher "$name"
    fi
  done <<< "$packages"
  (( ${#unpublished[@]} > 0 )) || return 0
  for name in "${unpublished[@]}"; do
    path=${name#*$'\t'}
    name=${name%%$'\t'*}
    printf '%-8s %s\n' stopped "$name: never published, so it cannot take a Trusted Publisher. Publish its first version yourself, from the Trunk, logged in to npm:"
    first_publish_commands "$path"
  done
  echo "then run this again with --apply to add the Trusted Publisher ($APPLY_DOC)."
  exit "$EXIT_MISSING"
}

check_publishable_packages() {
  local name path
  if ! load_packages; then
    report unknown "Publishable packages: $failure"
    return
  fi
  if [[ -z "$packages" ]]; then
    report ok "Publishable packages: none"
    return
  fi
  while IFS=$'\t' read -r name path; do
    check_package_publisher "$name" "$path"
  done <<< "$packages"
}

# apply_if_missing <check> <apply>: runs the check without reporting it, then the apply when the step is missing.
apply_if_missing() {
  probing=true
  "$1"
  probing=false
  [[ "$last_status" != missing ]] || "$2"
}

parse_args() {
  while (( $# > 0 )); do
    case $1 in
      --apply)
        apply=true
        shift
        ;;
      --workflow)
        (( $# >= 2 )) || die "--workflow expects a file name, such as $DEFAULT_RELEASE_WORKFLOW"
        [[ "$2" =~ ^[A-Za-z0-9._-]+\.ya?ml$ ]] \
          || die "--workflow expects a file name in .github/workflows ending in .yml or .yaml, such as $DEFAULT_RELEASE_WORKFLOW; got '$2'"
        release_workflow=$2
        shift 2
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "unknown argument '$1'; run with --help for usage" ;;
    esac
  done
}

main() {
  parse_args "$@"
  if [[ "$apply" == true && ! -t 0 ]]; then
    token=$(cat)
    token=${token//[[:space:]]/}
  fi
  local top
  top=$(git rev-parse --show-toplevel 2> /dev/null) || die "expected to run inside a git checkout of the Consumer"
  cd "$top" || die "cannot enter the checkout at $top"
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  load_repo
  load_changesets_config
  echo "Consumer $repo (${visibility,,}), Trunk $trunk, release caller $release_workflow"

  if [[ "$apply" == true ]]; then
    apply_if_missing check_actions_approve_prs apply_actions_approve_prs
    apply_if_missing check_environment apply_environment
    apply_if_missing check_version_pr_token apply_version_pr_token
    apply_package_publishers
  fi

  check_check_package_caller
  check_release_caller
  check_actions_approve_prs
  check_environment
  check_version_pr_token
  check_publishable_packages

  if (( missing_count > 0 )); then
    exit "$EXIT_MISSING"
  elif (( unknown_count > 0 )); then
    exit "$EXIT_UNKNOWN"
  fi
}

main "$@"
