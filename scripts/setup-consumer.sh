#!/usr/bin/env bash
set -uo pipefail

readonly WORKFLOWS_REPO="duyquangnvx/workflows"
readonly SETUP_DOC="https://github.com/$WORKFLOWS_REPO/blob/v1/docs/setup.md"
readonly APPLY_DOC="$SETUP_DOC#apply-the-missing-settings"
readonly DEFAULT_RELEASE_WORKFLOW="release.yml"
readonly EXIT_MISSING=1
readonly EXIT_ERROR=2
readonly EXIT_UNKNOWN=3

readonly GET_NOT_FOUND=4
readonly PER_PAGE=100
readonly EXCERPT_LENGTH=300
readonly ENVIRONMENT="release"
readonly SECRET="VERSION_PR_TOKEN"
readonly DEFAULT_TRUNK="main"
readonly MIN_PNPM="11.1.3"
readonly LINE_AND_PRERELEASE_BRANCHES=("release/*" "next")
readonly NPMJS_HOST="registry.npmjs.org"
readonly REPOSITORY_ROOT="."
# npm refuses every command in a project whose devEngines names another package manager, such as pnpm;
# --force makes that a warning and changes nothing else for npm config get, npm view and npm trust github.
readonly NPM_FORCE=--force
readonly NPM_READ_FLAGS=(--json "$NPM_FORCE")
# https://github.com/eemeli/yaml: no dependencies and no install scripts.
readonly YAML_PACKAGE="yaml@2.9.1"

readonly JSON_PROGRAM='
const text = require("fs").readFileSync(0, "utf8");
let d;
try {
  d = JSON.parse(text);
} catch (error) {
  console.error("expected JSON, got: " + text.slice(0, '"$EXCERPT_LENGTH"'));
  process.exit(1);
}
const value = new Function("d", "return (" + process.argv[1] + ")")(d);
const show = (x) => (typeof x === "string" ? x : JSON.stringify(x));
if (Array.isArray(value)) value.forEach((x) => console.log(show(x)));
else if (value !== null && value !== undefined) console.log(show(value));
'

# Prints the repository (owner/name) and workflow path of the SLSA provenance among the npm attestations on stdin:
# https://github.com/npm/registry/blob/main/docs/attestations.md, https://slsa.dev/spec/v1.0/provenance and
# https://slsa-framework.github.io/github-actions-buildtypes/workflow/v1
readonly PROVENANCE_PROGRAM='
const text = require("fs").readFileSync(0, "utf8");
const fail = (message) => {
  console.error(message);
  process.exit(1);
};
let attestations;
try {
  attestations = JSON.parse(text).attestations || [];
} catch (error) {
  fail("expected JSON attestations, got: " + text.slice(0, '"$EXCERPT_LENGTH"'));
}
const slsa = attestations.find((a) => a.predicateType === "https://slsa.dev/provenance/v1");
if (!slsa) fail("expected a SLSA provenance attestation, found: " + attestations.map((a) => a.predicateType).join(", "));
let workflow;
try {
  const statement = JSON.parse(Buffer.from(slsa.bundle.dsseEnvelope.payload, "base64").toString("utf8"));
  workflow = statement.predicate.buildDefinition.externalParameters.workflow;
} catch (error) {
  fail("expected the SLSA provenance to name its workflow: " + error.message);
}
if (!workflow || typeof workflow.repository !== "string" || typeof workflow.path !== "string") {
  fail("expected the SLSA provenance to name a workflow repository and path, got: " + JSON.stringify(workflow));
}
console.log(workflow.repository.replace(/^https:\/\/github\.com\//, "") + " " + workflow.path);
'

readonly NPMRC_REGISTRIES_PROGRAM='
const fs = require("fs");
const [alone, everywhere] = process.argv.slice(1).map((file) => {
  let config;
  try {
    config = JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    config = null;
  }
  if (config === null || typeof config.registry !== "string") {
    console.log("unknown\texpected pnpm config list to print a JSON object with a registry");
    process.exit(0);
  }
  return config;
});
const missing = (reason) => console.log("missing\t" + reason);
const holdsCredentials = (value) => URL.canParse(value) && new URL(value).username + new URL(value).password !== "";
const shown = (registry) => {
  if (!URL.canParse(registry)) return "a registry that is not a URL";
  const { protocol, host, pathname } = new URL(registry);
  return protocol + "//" + host + pathname.replace(/\/+$/, "");
};
const scopeKey = (name) => (name.startsWith("@") ? name.split("/")[0] + ":registry" : "registry");
const registryFor = (config, name) => shown(config[scopeKey(name)] || config.registry);

const tokens = Object.keys(alone).filter((key) => /(^|:)(_authToken|_auth|_password|key)$/.test(key) || holdsCredentials(alone[key]));
if (tokens.length > 0) missing("the project\u0027s .npmrc holds a token (" + tokens.join(", ") + ")");

for (const line of fs.readFileSync(0, "utf8").split("\n").filter(Boolean)) {
  const [name, dir] = line.split("\t");
  let publishConfig;
  try {
    publishConfig = JSON.parse(fs.readFileSync(dir + "/package.json", "utf8")).publishConfig || {};
  } catch {
    console.log("unknown\texpected " + dir + "/package.json to be JSON");
    continue;
  }
  const mapped = registryFor(alone, name);
  const but = ", but the project\u0027s .npmrc gives it " + mapped;
  const named = [publishConfig[scopeKey(name)], publishConfig.registry].filter(Boolean).map(shown);
  const other = named.find((registry) => registry !== mapped);
  if (other) missing(name + "\u0027s publishConfig names " + other + but);
  else if (named.length === 0 && registryFor(everywhere, name) !== mapped) missing(name + " publishes to " + registryFor(everywhere, name) + but);
}
'

readonly ENVIRONMENT_PUT_PROGRAM='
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

# https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#on
readonly RELEASE_CALLER_PROGRAM='
const caller = JSON.parse(require("fs").readFileSync(0, "utf8"));
const [releaseWorkflow, trunk, defaultTrunk, visibility, environment, ...branches] = process.argv.slice(1);
const isMap = (x) => typeof x === "object" && x !== null && !Array.isArray(x);
if (!isMap(caller) || !isMap(caller.jobs) || !caller.on) process.exit(1);
const missing = [];
const unknown = [];

// ? and + repeat the character before them, so that character is not literal.
const literalPrefix = (glob) => glob.match(/^(?:[^*?+[\\](?![?+]))*/)[0];

const events = isMap(caller.on) ? caller.on : Object.fromEntries([].concat(caller.on).map((event) => [event, null]));
const push = isMap(events.push) ? events.push : {};
if (!("push" in events)) {
  missing.push("it does not run on push; its push branches must be " + branches.join(", "));
} else if (!push.branches) {
  missing.push("its push names no branches; they must be " + branches.join(", "));
} else {
  const patterns = [].concat(push.branches).map(String);
  const absent = branches.filter((branch) => !patterns.includes(branch));
  const excluded = patterns.filter((pattern) => pattern.startsWith("!"));
  const globs = patterns.filter((pattern) => !excluded.includes(pattern) && /[*?+[]/.test(pattern));
  const mayCover = (glob, branch) => branch.startsWith(literalPrefix(glob));
  const lacking = absent.filter((branch) => !globs.some((glob) => mayCover(glob, branch)));
  const uncertain = absent.filter((branch) => !lacking.includes(branch));
  const covering = globs.filter((glob) => uncertain.some((branch) => mayCover(glob, branch)));
  if (lacking.length > 0) missing.push("its push branches lack " + lacking.join(", "));
  if (uncertain.length > 0) {
    unknown.push("its push branches may cover " + uncertain.join(", ") + " through " + covering.join(", ") + ", which this does not evaluate");
  }
  if (excluded.length > 0) unknown.push("its push branches exclude " + excluded.join(", ") + ", which this does not evaluate");
}
for (const filter of ["paths", "paths-ignore"].filter((name) => name in push)) {
  unknown.push("its push has " + filter + ", which this does not evaluate");
}

const callingJobs = Object.entries(caller.jobs).filter(([, job]) => isMap(job) && String(job.uses).startsWith(releaseWorkflow + "@"));
if (callingJobs.length === 0) missing.push("no job calls " + releaseWorkflow);
for (const [id, job] of callingJobs) {
  if ("if" in job) unknown.push("its job " + id + " has an if, which this does not evaluate");
  const inputs = isMap(job.with) ? job.with : {};
  const input = (name) => {
    const value = String(inputs[name] ?? "");
    if (!/\$\{\{/.test(value)) return value;
    unknown.push("it passes " + name + ": " + value + ", an expression this does not evaluate");
    return null;
  };
  const passedTrunk = input("trunk");
  if (passedTrunk !== null && (passedTrunk || defaultTrunk) !== trunk) {
    missing.push(passedTrunk ? "it passes trunk: " + passedTrunk + ", not " + trunk : "it passes no trunk: " + trunk);
  }
  const passedEnvironment = input("environment");
  if (visibility === "PUBLIC" && passedEnvironment === "") {
    missing.push("it passes no environment: " + environment + ", which a public repo needs");
  } else if (visibility === "PUBLIC" && passedEnvironment !== null && passedEnvironment !== environment) {
    missing.push("it passes environment: " + passedEnvironment + ", not " + environment);
  } else if (visibility !== "PUBLIC" && passedEnvironment) {
    missing.push("it passes environment: " + passedEnvironment + ", which a private repo must not");
  }
}
const passesToken = ([, job]) => isMap(job.secrets) && Boolean(job.secrets["version-pr-token"]);
console.log(JSON.stringify({
  missing,
  unknown,
  everyJobPassesToken: callingJobs.length === 0 ? null : callingJobs.every(passesToken),
  someJobPassesToken: callingJobs.some(passesToken),
}));
'

# Changesets reads ignore as globs in order, where a later "!" pattern takes a package back out.
readonly CHANGESETS_IGNORES='
(d.ignore || []).reduce((ignored, glob) => {
  const matches = (pattern) => require("path").matchesGlob(process.env.PACKAGE, pattern);
  return glob.startsWith("!") ? ignored && !matches(glob.slice(1)) : ignored || matches(glob);
}, false)
'

missing_count=0
unknown_count=0
release_workflow=$DEFAULT_RELEASE_WORKFLOW
scratch=""
repo=""
visibility=""
permission=""
trunk=$DEFAULT_TRUNK
apply=false
token=""
access=""
release_caller_findings=""
release_caller_fault=""

usage() {
  cat << EOF
Usage: setup-consumer.sh [--apply] [--workflow <file>]

Reports each step of this Consumer's setup as ok, missing, unknown (could not be read) or n/a.
Run it inside the Consumer's checkout. It changes nothing unless given --apply.

Options:
  --apply            first make the missing GitHub settings, then report (see below)
  --workflow <file>  the caller workflow that calls release.yml, in .github/workflows/
                     (default: $DEFAULT_RELEASE_WORKFLOW); its Trusted Publishers must name it

--apply adds only what is missing, so running it again changes nothing:
  - Actions may create and approve pull requests; the default workflow permissions stay.
  - In a public repo, the Environment $ENVIRONMENT: the Trunk, $(join " and " "${LINE_AND_PRERELEASE_BRANCHES[@]}") as deployment
    branches, and you as required reviewer when it has none, able to approve your own runs.
  - The secret $SECRET: the token on stdin, when the release caller passes version-pr-token.
At a package npm does not have yet it stops before the report, with the commands that publish it.

What the report reads:
  Trunk               baseBranch in .changeset/config.json, else $DEFAULT_TRUNK
  secret              by name only
  Trusted Publishers  npm shows them only after a one-time password, so this reads how each package's
                      latest version was published; npm login is not needed.
                      The Environment a Trusted Publisher names is not checked.

Needs gh logged in, git, node, pnpm, npm and curl; npm exec fetches the yaml package.
Reading the Actions setting and the secret, and --apply, need admin access to the repository.

Exit status:
  0  every step is ok or n/a
  $EXIT_MISSING  a step is missing
  $EXIT_ERROR  it could not run, or a change --apply made failed
  $EXIT_UNKNOWN  no step is missing, but some could not be read
EOF
}

die() {
  echo "setup-consumer: $1" >&2
  exit "$EXIT_ERROR"
}

report() {
  local status=$1 text=$2
  printf '%-8s %s\n' "$status" "$text"
  case $status in
    missing)
      missing_count=$((missing_count + 1))
      return "$EXIT_MISSING"
      ;;
    unknown)
      unknown_count=$((unknown_count + 1))
      return "$EXIT_UNKNOWN"
      ;;
  esac
}

applied() {
  printf '%-8s %s\n' applied "$1"
}

skipped() {
  printf '%-8s %s\n' skipped "$1"
}

json() {
  node -e "$JSON_PROGRAM" "$1"
}

stderr_line() {
  tr '\n' ' ' < "$scratch/stderr"
}

api_get() {
  local response
  if response=$(gh api "$1" 2> "$scratch/stderr"); then
    printf '%s' "$response"
    return 0
  fi
  [[ $(json 'd.status' <<< "$response" 2> /dev/null) != 404 ]] || return "$GET_NOT_FOUND"
  printf '%s' "GET $1 failed: $(stderr_line)"
  return 1
}

api_write() {
  local method=$1 path=$2 expected=$3
  shift 3
  gh api -X "$method" "$path" "$@" > /dev/null 2> "$scratch/stderr" \
    || die "$method $path failed: $(stderr_line); expected it to $expected"
}

require_admin() {
  local step=$1 verb=$2
  [[ "$permission" != ADMIN ]] || return 0
  if [[ "$verb" == read ]]; then
    report unknown "$step: needs admin access to $repo to read"
  else
    skipped "$step: needs admin access to $repo to change"
    return 1
  fi
}

branch_policy_names() {
  json '(d.branch_policies || []).filter((p) => (p.type || "branch") === "branch").map((p) => p.name)'
}

deployment_branches() {
  printf '%s\n' "$trunk" "${LINE_AND_PRERELEASE_BRANCHES[@]}"
}

join() {
  local separator=$1 result=$2
  shift 2
  local item
  for item in "$@"; do
    result+="$separator$item"
  done
  printf '%s' "$result"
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

workflows_calling() {
  local workflow=$1 file
  for file in .github/workflows/*.yml .github/workflows/*.yaml; do
    [[ -f "$file" ]] || continue
    if grep -qE "uses:[[:space:]]*[\"']?$WORKFLOWS_REPO/\.github/workflows/${workflow//./\\.}@" "$file"; then
      echo "$file"
    fi
  done
}

pnpm_at_least_minimum() {
  local number='(0|[1-9][0-9]*)' major minor patch prerelease min_major min_minor min_patch
  [[ "$1" =~ ^pnpm@$number\.$number\.$number(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$ ]] || return 1
  major=${BASH_REMATCH[1]} minor=${BASH_REMATCH[2]} patch=${BASH_REMATCH[3]} prerelease=${BASH_REMATCH[4]}
  IFS=. read -r min_major min_minor min_patch <<< "$MIN_PNPM"
  (( major == min_major )) || return $(( major < min_major ))
  (( minor == min_minor )) || return $(( minor < min_minor ))
  (( patch == min_patch )) || return $(( patch < min_patch ))
  [[ -z "$prerelease" ]]
}

check_pnpm_version() {
  local step="pnpm version" manager
  local wanted="\"pnpm@<version>\", an exact version from $MIN_PNPM on ($SETUP_DOC#1-use-pnpm-${MIN_PNPM//./}-or-later)"
  if [[ ! -e package.json ]]; then
    report missing "$step: no package.json at the repository root; add one whose packageManager is $wanted"
    return
  fi
  if ! manager=$(json 'd && d.packageManager' 2> "$scratch/stderr" < package.json); then
    report unknown "$step: the root package.json: $(stderr_line)"
    return
  fi
  if [[ -z "$manager" ]]; then
    report missing "$step: the root package.json has no packageManager; set it to $wanted"
  elif pnpm_at_least_minimum "$manager"; then
    report ok "$step: ${manager%%+*}"
  else
    report missing "$step: packageManager is $manager; set it to $wanted"
  fi
}

check_check_package_caller() {
  local callers
  callers=$(workflows_calling check-package.yml)
  if [[ -n "$callers" ]]; then
    report ok "check-package caller: ${callers//$'\n'/, }"
  else
    report missing "check-package caller: no workflow in .github/workflows calls $WORKFLOWS_REPO/.github/workflows/check-package.yml; add it ($SETUP_DOC#2-check-packages-on-pull-requests)"
  fi
}

released_with_config_access() {
  local name=$1 dir=$2 answer registry host
  [[ "$name" == @*/* ]] || return 1
  if ! answer=$({ json '!d.version || Boolean(d.publishConfig && d.publishConfig.access)' < "$dir/package.json"; } 2> "$scratch/stderr"); then
    printf '%s' "$dir/package.json: $(stderr_line)"
    return "$EXIT_UNKNOWN"
  fi
  [[ "$answer" == false ]] || return 1
  if ! answer=$(PACKAGE=$name json "$CHANGESETS_IGNORES" < .changeset/config.json 2> "$scratch/stderr"); then
    printf '%s' "cannot match $name against the config's ignore, which needs Node.js 22.5 or later: $(stderr_line)"
    return "$EXIT_UNKNOWN"
  fi
  [[ "$answer" == false ]] || return 1
  if ! registry=$(package_registry "$name" "$dir"); then
    printf '%s' "$registry"
    return "$EXIT_UNKNOWN"
  fi
  if ! host=$(registry_host "$registry"); then
    printf '%s' "expected the registry of $name to be a URL"
    return "$EXIT_UNKNOWN"
  fi
  [[ "$host" == "$NPMJS_HOST" ]]
}

check_changesets_config() {
  local step="Changesets config" file=".changeset/config.json" doc="$SETUP_DOC#3-add-changesets"
  local shown=${access:-unset} packages name dir reason rc unread=() restricted=()
  if [[ ! -f "$file" ]]; then
    report missing "$step: no $file; run pnpm add -Dw @changesets/cli@^3, then pnpm changeset init ($doc)"
    return
  fi
  if [[ "$access" == public ]]; then
    report ok "$step: access is public"
    return
  fi
  if [[ "$visibility" != PUBLIC ]]; then
    report ok "$step: access is $shown, which releases scoped packages as restricted unless their publishConfig.access is public"
    return
  fi
  if ! packages=$(publishable_packages); then
    report unknown "$step: $packages"
    return
  fi
  while IFS=$'\t' read -r name dir; do
    reason=$(released_with_config_access "$name" "$dir")
    rc=$?
    if (( rc == 0 )); then
      restricted+=("$name")
    elif (( rc == EXIT_UNKNOWN )); then
      unread+=("$reason")
    fi
  done <<< "$packages"
  if (( ${#restricted[@]} > 0 )); then
    report missing "$step: access is $shown, so Changesets releases $(join ", " "${restricted[@]}") as restricted; set \"access\": \"public\" in $file, or publishConfig.access to \"restricted\" in a package meant to be so ($doc)"
  fi
  (( ${#unread[@]} == 0 )) || report unknown "$step: $(join "; " "${unread[@]}")"
  if (( ${#restricted[@]} + ${#unread[@]} == 0 )); then
    report ok "$step: access is $shown, and no public scoped package relies on it"
  fi
}

# pnpm config list prints one merged configuration, and drops a project .npmrc's credentials that name environment
# variables. A user .npmrc keeps them, so this gives pnpm the project's as the user's, in a directory with no other.
npmrc_alone() {
  local dir="$scratch/npmrc-alone" file="$PWD/.npmrc" variable
  mkdir -p "$dir/project" "$dir/config"
  (
    while IFS= read -r variable; do
      [[ ! "${variable,,}" =~ ^p?npm_config_ ]] || unset "$variable"
    done < <(compgen -e)
    cd "$dir/project" && npm_config_userconfig="$file" XDG_CONFIG_HOME="$dir/config" pnpm config list --json
  )
}

check_npmrc_registries() {
  local step=".npmrc registries" packages="" listing_error="" findings faults unknowns
  if ! npmrc_alone > "$scratch/npmrc-alone.json" 2> /dev/null || ! pnpm config list --json > "$scratch/pnpm-config.json" 2> /dev/null; then
    report unknown "$step: pnpm config list failed; run it in the checkout to see why"
    return
  fi
  packages=$(publishable_packages) || { listing_error=$packages; packages=""; }
  findings=$(node -e "$NPMRC_REGISTRIES_PROGRAM" "$scratch/npmrc-alone.json" "$scratch/pnpm-config.json" <<< "$packages" 2> /dev/null) \
    || { report unknown "$step: could not compare the registries pnpm config list gives"; return; }
  faults=$(sed -n $'s/^missing\t//p' <<< "$findings")
  unknowns=$(sed -n $'s/^unknown\t//p' <<< "$findings")
  [[ -z "$listing_error" ]] || unknowns+="${unknowns:+; }$listing_error"
  [[ -z "$faults" ]] || report missing "$step: ${faults//$'\n'/; } ($SETUP_DOC#4-keep-registries-in-the-projects-npmrc)"
  [[ -z "$unknowns" ]] || report unknown "$step: ${unknowns//$'\n'/; }"
  [[ -z "$faults$unknowns" ]] || return
  if [[ -f .npmrc ]]; then
    report ok "$step: the project's .npmrc gives every Publishable package the registry it publishes to, and holds no token"
  else
    report n/a "$step: no .npmrc, and every Publishable package publishes to npmjs.org"
  fi
}

check_release_caller() {
  local file=".github/workflows/$release_workflow" callers
  callers=$(workflows_calling release.yml)
  if grep -qxF "$file" <<< "$callers"; then
    report ok "release caller: $file"
  elif [[ -n "$callers" ]]; then
    report missing "release caller: $file does not call $WORKFLOWS_REPO/.github/workflows/release.yml, but ${callers//$'\n'/, } does; pass --workflow ${callers##*/} if that is the release caller"
  else
    report missing "release caller: $file does not call $WORKFLOWS_REPO/.github/workflows/release.yml; add it ($SETUP_DOC#5-release-on-push)"
  fi
}

# npm exec runs in the scratch directory, so neither the Consumer's devEngines nor its .npmrc applies to it.
parse_yaml() {
  local file=$PWD/$1 parsed fault
  if parsed=$(cd "$scratch" && npm exec --yes --prefer-offline --loglevel=error --package="$YAML_PACKAGE" -- yaml --json --single --strict \
    < "$file" 2> "$scratch/stderr"); then
    printf '%s' "$parsed"
    return
  fi
  fault=$(grep -m 1 'Error: ' "$scratch/stderr") || fault=$(stderr_line)
  printf '%s' "$1 could not be parsed: $fault"
  return 1
}

load_release_caller() {
  local file=".github/workflows/$release_workflow" branches=() caller
  workflows_calling release.yml | grep -qxF "$file" || return 0
  if ! caller=$(parse_yaml "$file"); then
    release_caller_fault=$caller
    return
  fi
  mapfile -t branches < <(deployment_branches)
  release_caller_findings=$(node -e "$RELEASE_CALLER_PROGRAM" "$WORKFLOWS_REPO/.github/workflows/release.yml" "$trunk" "$DEFAULT_TRUNK" "$visibility" "$ENVIRONMENT" "${branches[@]}" \
    <<< "$caller" 2> /dev/null) || release_caller_fault="expected $file to be a workflow, with on and jobs"
}

check_release_caller_settings() {
  local step="release caller settings" branches=() missing unknown
  if [[ -n "$release_caller_fault" ]]; then
    report unknown "$step: $release_caller_fault"
    return
  elif [[ -z "$release_caller_findings" ]]; then
    report n/a "$step: no release caller"
    return
  fi
  missing=$(json 'd.missing.join("; ")' <<< "$release_caller_findings")
  unknown=$(json 'd.unknown.join("; ")' <<< "$release_caller_findings")
  [[ -z "$missing" ]] || report missing "$step: $missing ($SETUP_DOC#5-release-on-push)"
  [[ -z "$unknown" ]] || report unknown "$step: $unknown"
  if [[ -z "$missing$unknown" ]]; then
    mapfile -t branches < <(deployment_branches)
    report ok "$step: push branches $(join ", " "${branches[@]}"), and the trunk and environment a ${visibility,,} repo passes"
  fi
  check_version_pr_checks "$(json 'd.everyJobPassesToken' <<< "$release_caller_findings")"
}

json_boolean() {
  local value
  value=$(json "$1" 2> /dev/null) && [[ "$value" =~ ^(true|false)$ ]] && printf '%s' "$value"
}

# The branch says whether it is protected even where the plan refuses to list rules, as GitHub Free does for a private repo.
trunk_requires_checks() {
  local rules_path="repos/$repo/rules/branches/$trunk?per_page=$PER_PAGE" branch_path="repos/$repo/branches/$trunk"
  local rules branch rules_rc rc required
  rules=$(api_get "$rules_path")
  rules_rc=$?
  if (( rules_rc == 0 )); then
    if ! required=$(json_boolean 'd.every((r) => typeof r.type === "string")
      ? d.some((r) => r.type === "required_status_checks" && [...r.parameters.required_status_checks].length > 0)
      : null' <<< "$rules"); then
      printf '%s' "expected GET $rules_path to give a list of rules"
      return 1
    elif [[ "$required" == true ]]; then
      echo true
      return
    fi
  fi
  branch=$(api_get "$branch_path")
  rc=$?
  if (( rc == GET_NOT_FOUND )); then
    printf '%s' "$repo has no branch $trunk"
    return 1
  elif (( rc != 0 )); then
    printf '%s' "$branch"
    return 1
  fi
  if ! required=$(json_boolean 'd.protected === false
    ? false
    : d.protected === true && Array.isArray(d.protection.required_status_checks.contexts)
      ? d.protection.required_status_checks.contexts.length > 0
      : null' <<< "$branch"); then
    printf '%s' "expected GET $branch_path to say whether $trunk is protected and by which checks"
    return 1
  fi
  if (( rules_rc != 0 )) && [[ $(json 'd.protected' <<< "$branch") != false ]]; then
    printf '%s' "${rules:-the rules of $trunk are not readable}"
    return 1
  fi
  echo "$required"
}

check_version_pr_checks() {
  local passes_token=$1 step="checks on the Version PR" required
  case $passes_token in
    true) report ok "$step: the release caller passes version-pr-token" ;;
    false)
      if ! required=$(trunk_requires_checks); then
        report unknown "$step: $required"
      elif [[ "$required" == true ]]; then
        report missing "$step: $trunk requires checks, which do not run on a Version PR the release caller opens without version-pr-token; pass it ($SETUP_DOC#5-release-on-push)"
      else
        report ok "$step: $trunk requires none"
      fi
      ;;
  esac
}

check_actions_approve_prs() {
  local step="Actions may create and approve pull requests" permissions value
  require_admin "$step" read || return
  if ! permissions=$(api_get "repos/$repo/actions/permissions/workflow"); then
    report unknown "$step: ${permissions:-not readable}"
    return
  fi
  value=$(json 'd.can_approve_pull_request_reviews' <<< "$permissions")
  case $value in
    true) report ok "$step" ;;
    false) report missing "$step: run this with --apply ($APPLY_DOC)" ;;
    *) report unknown "$step: expected can_approve_pull_request_reviews to be true or false, got '$value'" ;;
  esac
}

apply_actions_approve_prs() {
  local path="repos/$repo/actions/permissions/workflow" permissions put
  permissions=$(api_get "$path") || die "${permissions:-GET $path found nothing}"
  put=$(json 'JSON.stringify({default_workflow_permissions: d.default_workflow_permissions, can_approve_pull_request_reviews: true})' <<< "$permissions")
  api_write PUT "$path" "let Actions create and approve pull requests" --input - <<< "$put"
  applied "Actions may create and approve pull requests"
}

check_environment() {
  local step="Environment $ENVIRONMENT" branches=() problems=() absent=()
  local environment policies reviewers policy names branch rc listed
  if [[ "$visibility" != PUBLIC ]]; then
    report n/a "$step: not applicable in a ${visibility,,} repo, where merging the Version PR is the only gate"
    return
  fi
  mapfile -t branches < <(deployment_branches)
  listed=$(join ", " "${branches[@]}")
  environment=$(api_get "repos/$repo/environments/$ENVIRONMENT")
  rc=$?
  if (( rc == GET_NOT_FOUND )); then
    report missing "$step: does not exist; run this with --apply to create it with you as required reviewer and deployment branches $listed ($APPLY_DOC)"
    return
  elif (( rc != 0 )); then
    report unknown "$step: $environment"
    return
  fi
  reviewers=$(json '(d.protection_rules || []).filter((r) => r.type === "required_reviewers" && (r.reviewers || []).length > 0).length' <<< "$environment")
  (( reviewers > 0 )) || problems+=("no required reviewer")
  policy=$(json 'd.deployment_branch_policy == null ? "all" : d.deployment_branch_policy.custom_branch_policies ? "custom" : "protected"' <<< "$environment")
  case $policy in
    all) problems+=("allows every branch, not only $listed") ;;
    protected) problems+=("allows protected branches, not the branch policies $listed") ;;
    custom)
      if ! policies=$(api_get "repos/$repo/environments/$ENVIRONMENT/deployment-branch-policies?per_page=$PER_PAGE"); then
        report unknown "$step: ${policies:-its deployment branch policies are not readable}"
        return
      fi
      names=$(branch_policy_names <<< "$policies")
      for branch in "${branches[@]}"; do
        grep -qxF -- "$branch" <<< "$names" || absent+=("$branch")
      done
      (( ${#absent[@]} == 0 )) || problems+=("no deployment branch policy for $(join ", " "${absent[@]}"), so GitHub rejects a publish from there")
      ;;
  esac
  if (( ${#problems[@]} == 0 )); then
    report ok "$step: required reviewer, deployment branches $listed"
  else
    report missing "$step: $(join "; " "${problems[@]}"); run this with --apply ($APPLY_DOC)"
  fi
}

viewer_id() {
  local viewer id
  viewer=$(api_get user) || die "${viewer:-GET user found nothing}"
  id=$(json 'd.id' <<< "$viewer")
  [[ "$id" =~ ^[0-9]+$ ]] || die "expected GET user to give a numeric id, got: $viewer"
  printf '%s' "$id"
}

apply_environment() {
  local step="Environment $ENVIRONMENT" path="repos/$repo/environments/$ENVIRONMENT" existing="null" response put rc names branch me
  local branches=()
  require_admin "$step" change || return
  response=$(api_get "$path")
  rc=$?
  if (( rc == 0 )); then
    existing=$response
  elif (( rc != GET_NOT_FOUND )); then
    die "$response"
  fi
  put=$(node -e "$ENVIRONMENT_PUT_PROGRAM" <<< "$existing") || die "expected GET $path to give JSON, got: $existing"
  if [[ "$put" == needs-reviewer ]]; then
    me=$(viewer_id) || exit "$EXIT_ERROR"
    put=$(node -e "$ENVIRONMENT_PUT_PROGRAM" "$me" <<< "$existing") || die "expected GET $path to give JSON, got: $existing"
  fi
  if [[ -n "$put" ]]; then
    api_write PUT "$path" "make $step with a required reviewer and deployment branch policies" --input - <<< "$put"
  fi
  response=$(api_get "$path/deployment-branch-policies?per_page=$PER_PAGE") || die "${response:-GET $path/deployment-branch-policies found nothing}"
  names=$(branch_policy_names <<< "$response")
  mapfile -t branches < <(deployment_branches)
  for branch in "${branches[@]}"; do
    grep -qxF -- "$branch" <<< "$names" && continue
    api_write POST "$path/deployment-branch-policies" "allow $branch to deploy to $step" -f "name=$branch" -f type=branch
  done
  applied "$step: required reviewer, deployment branches $(join ", " "${branches[@]}")"
}

check_version_pr_token() {
  local step="secret $SECRET" response rc
  if [[ -n "$release_caller_fault" ]]; then
    report unknown "$step: $release_caller_fault"
    return
  elif [[ -z "$release_caller_findings" || $(json 'd.someJobPassesToken' <<< "$release_caller_findings") != true ]]; then
    report n/a "$step: the release caller passes no version-pr-token"
    return
  fi
  require_admin "$step" read || return
  response=$(api_get "repos/$repo/actions/secrets/$SECRET")
  rc=$?
  if (( rc == 0 )); then
    report ok "$step"
  elif (( rc == GET_NOT_FOUND )); then
    report missing "$step: make the token version-pr-token describes and pass it on stdin to --apply ($APPLY_DOC)"
  else
    report unknown "$step: $response"
  fi
}

apply_version_pr_token() {
  local step="secret $SECRET"
  if [[ -z "$token" ]]; then
    skipped "$step: no token on stdin"
    return
  fi
  printf '%s' "$token" | gh secret set "$SECRET" --repo "$repo" > /dev/null 2> "$scratch/stderr" \
    || die "gh secret set $SECRET --repo $repo failed: $(stderr_line); expected it to save the token from stdin as $step"
  applied "$step"
}

npm_error_code() {
  json 'd.error && d.error.code' <<< "$1" 2> /dev/null
}

npm_error_summary() {
  json 'd.error && d.error.summary' <<< "$1" 2> /dev/null || tr '\n' ' ' <<< "$1"
}

# npm view prints a field's value as JSON, inside an array on npm 12, and nothing when the version lacks the field.
npm_field() {
  [[ -n "${1//[[:space:]]/}" ]] || return 0
  json 'Array.isArray(d) ? d[0] : d' <<< "$1"
}

npm_config() {
  local value
  value=$(npm config get "$1" "$NPM_FORCE" 2> "$scratch/stderr") || { printf '%s' "npm config get $1 failed: $(stderr_line)"; return 1; }
  [[ "$value" == undefined ]] || printf '%s' "$value"
}

package_registry() {
  local name=$1 dir=$2 registry=""
  if [[ -f "$dir/package.json" ]]; then
    registry=$(json 'd.publishConfig && d.publishConfig.registry' < "$dir/package.json" 2> "$scratch/stderr") \
      || { printf '%s' "$dir/package.json: $(stderr_line)"; return 1; }
  fi
  if [[ -z "$registry" && "$name" == @*/* ]]; then
    registry=$(npm_config "${name%%/*}:registry") || { printf '%s' "$registry"; return 1; }
  fi
  if [[ -z "$registry" ]]; then
    registry=$(npm_config registry) || { printf '%s' "$registry"; return 1; }
  fi
  printf '%s' "$registry"
}

without_credentials() {
  node -e 'const url = new URL(process.argv[1]); url.username = url.password = ""; process.stdout.write(url.href)' "$1"
}

registry_host() {
  node -e 'process.stdout.write(new URL(process.argv[1]).host)' "$1" 2> /dev/null
}

dir_label() {
  if [[ "$1" == "$REPOSITORY_ROOT" ]]; then
    printf 'the repository root'
  else
    printf '%s' "$1"
  fi
}

add_publisher() {
  local want args=(npm trust github "$1" --file "$release_workflow" --repo "$repo")
  if [[ "$visibility" == PUBLIC ]]; then
    want="$repo, $release_workflow, Environment $ENVIRONMENT"
    args+=(--env "$ENVIRONMENT")
  else
    want="$repo, $release_workflow, no Environment"
  fi
  args+=(--allow-publish --yes "$NPM_FORCE")
  printf '%s\n  %s\n%s' "add a Trusted Publisher for $want by running this in your terminal, where npm asks for its one-time password:" \
    "${args[*]}" "         if you already added it, it shows here after the first Release from CI ($SETUP_DOC#add-the-trusted-publishers)"
}

publisher_unknown() {
  printf 'unknown\n%s' "$1: Trusted Publisher unknown: $2"
}

# A package's Trusted Publisher is not readable without npm's one-time password, so this reads who published its
# latest version: Trusted Publishing from GitHub Actions, and in a public repo the provenance naming the workflow.
publisher_verdict() {
  local name=$1 dir=$2 registry host out publisher url source wanted=".github/workflows/$release_workflow"
  if ! registry=$(package_registry "$name" "$dir"); then
    publisher_unknown "$name" "$registry"
    return
  fi
  if ! host=$(registry_host "$registry"); then
    publisher_unknown "$name" "expected its registry to be a URL"
    return
  fi
  if [[ "$host" != "$NPMJS_HOST" ]]; then
    printf 'n/a\n%s' "$name: Trusted Publisher not applicable: $(without_credentials "$registry") is not npmjs.org"
    return
  fi
  if ! out=$(npm view "$name" _npmUser.trustedPublisher.id "${NPM_READ_FLAGS[@]}" 2> /dev/null); then
    if [[ $(npm_error_code "$out") == E404 ]]; then
      printf 'unpublished\n%s' "$name: never published, so it cannot take a Trusted Publisher; publish its first version by hand from $(dir_label "$dir"), then run this with --apply for the line that adds one ($APPLY_DOC)"
    else
      publisher_unknown "$name" "npm view failed: $(npm_error_summary "$out")"
    fi
    return
  fi
  if ! publisher=$(npm_field "$out" 2> "$scratch/stderr"); then
    publisher_unknown "$name" "$(stderr_line)"
    return
  fi
  if [[ "$publisher" != github ]]; then
    printf 'missing\n%s' "$name: latest version not published by Trusted Publishing; $(add_publisher "$name")"
    return
  fi
  if [[ "$visibility" != PUBLIC ]]; then
    printf 'ok\n%s' "$name: latest version published by Trusted Publishing from GitHub Actions (which workflow is not checked in a ${visibility,,} repo)"
    return
  fi
  if ! out=$(npm view "$name" dist.attestations.url "${NPM_READ_FLAGS[@]}" 2> /dev/null); then
    publisher_unknown "$name" "npm view failed: $(npm_error_summary "$out")"
    return
  fi
  if ! url=$(npm_field "$out" 2> "$scratch/stderr"); then
    publisher_unknown "$name" "$(stderr_line)"
    return
  fi
  if [[ -z "$url" ]]; then
    printf 'missing\n%s' "$name: latest version published by Trusted Publishing without provenance, which would name its repo and workflow; $(add_publisher "$name")"
    return
  fi
  if ! out=$(curl -fsS "$url" 2> "$scratch/stderr"); then
    publisher_unknown "$name" "GET $url failed: $(stderr_line)"
    return
  fi
  if ! source=$(node -e "$PROVENANCE_PROGRAM" <<< "$out" 2> "$scratch/stderr"); then
    publisher_unknown "$name" "$(stderr_line)"
    return
  fi
  if [[ "$source" == "$repo $wanted" ]]; then
    printf 'ok\n%s' "$name: latest version published by Trusted Publishing from $source"
  else
    printf 'missing\n%s' "$name: latest version published by Trusted Publishing from $source, not $repo $wanted; $(add_publisher "$name")"
  fi
}

check_package_publisher() {
  local verdict status
  verdict=$(publisher_verdict "$1" "$2")
  status=${verdict%%$'\n'*}
  [[ "$status" != unpublished ]] || status=missing
  report "$status" "${verdict#*$'\n'}"
}

publishable_packages() {
  local listing
  if ! listing=$(pnpm -r ls --depth -1 --json 2> "$scratch/stderr"); then
    printf '%s' "pnpm -r ls failed: $(stderr_line)"
    return 1
  fi
  json 'd.filter((p) => !p.private).map((p) => p.name + "\t" + (require("path").relative(process.cwd(), p.path).split(require("path").sep).join("/") || "'"$REPOSITORY_ROOT"'"))' <<< "$listing" 2> "$scratch/stderr" \
    || { printf '%s' "pnpm -r ls: $(stderr_line)"; return 1; }
}

first_publish_commands() {
  local dir=$1 publish="pnpm publish"
  [[ "$access" != public ]] || publish+=" --access public"
  [[ "$dir" == "$REPOSITORY_ROOT" ]] || publish="cd $dir && $publish"
  printf '  %s\n' "npm login" "pnpm install && pnpm run --if-present build" "$publish"
}

stop_at_unpublished_packages() {
  local packages name dir verdict entry unpublished=()
  packages=$(publishable_packages) || return 0
  [[ -n "$packages" ]] || return 0
  while IFS=$'\t' read -r name dir; do
    verdict=$(publisher_verdict "$name" "$dir")
    [[ "${verdict%%$'\n'*}" != unpublished ]] || unpublished+=("$name"$'\t'"$dir")
  done <<< "$packages"
  (( ${#unpublished[@]} > 0 )) || return 0
  for entry in "${unpublished[@]}"; do
    dir=${entry#*$'\t'}
    name=${entry%%$'\t'*}
    printf '%-8s %s\n' stopped "$name: never published, so it cannot take a Trusted Publisher. Publish its first version yourself, from the Trunk, logged in to npm:"
    first_publish_commands "$dir"
  done
  echo "then run this again with --apply for the line that adds its Trusted Publisher ($APPLY_DOC)."
  exit "$EXIT_MISSING"
}

check_publishable_packages() {
  local packages name dir
  if ! packages=$(publishable_packages); then
    report unknown "Publishable packages: $packages"
    return
  fi
  if [[ -z "$packages" ]]; then
    report ok "Publishable packages: none"
    return
  fi
  while IFS=$'\t' read -r name dir; do
    check_package_publisher "$name" "$dir"
  done <<< "$packages"
}

apply_if_missing() {
  local check=$1 apply_step=$2
  ("$check") > /dev/null
  (( $? != EXIT_MISSING )) || "$apply_step"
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
  load_release_caller

  if [[ "$apply" == true ]]; then
    apply_if_missing check_actions_approve_prs apply_actions_approve_prs
    apply_if_missing check_environment apply_environment
    apply_if_missing check_version_pr_token apply_version_pr_token
    stop_at_unpublished_packages
  fi

  check_pnpm_version
  check_check_package_caller
  check_changesets_config
  check_npmrc_registries
  check_release_caller
  check_release_caller_settings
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
