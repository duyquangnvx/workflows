#!/usr/bin/env bash
set -euo pipefail
failed=0
npm_install=(npm install --no-audit --no-fund --loglevel=error)

fail() {
  local pkg=$1 label=$2 out=$3
  failed=1
  printf -- '- %s: **failed**\n\n~~~\n%s\n~~~\n\n' "$label" "$out" >> "$REPORT"
  echo "::error title=check-package::$pkg fails $label; the job summary has the details"
}

check() {
  local pkg=$1 label=$2 out
  shift 2
  if out=$("$@" 2>&1); then
    echo "- $label: passed" >> "$REPORT"
  else
    fail "$pkg" "$label" "$out"
  fi
  printf '%s\n' "$out"
}

declare -A pkg_of tgz_of pack_error_of

pack_package() {
  local dir=$1 dest out tgzs
  pkg_of[$dir]=$(jq -er 'select(.name != null) | "\(.name)@\(.version)"' "$dir/package.json" 2> /dev/null) || pkg_of[$dir]=$dir
  dest=$(mktemp -d -p "$PACKS")
  if ! out=$(cd "$dir" && pnpm pack --pack-destination "$dest" 2>&1); then
    pack_error_of[$dir]=$out
    return
  fi
  printf '%s\n' "$out"
  tgzs=("$dest"/*.tgz)
  if (( ${#tgzs[@]} != 1 )) || [[ ! -f "${tgzs[0]}" ]]; then
    pack_error_of[$dir]="pnpm pack left no single tarball in $dest"
    return
  fi
  tgz_of[$dir]=${tgzs[0]}
}

check_repository() {
  local pkg=$1 manifest=$2 repository
  repository=$(jq -c '.repository // null' <<< "$manifest")
  if jq -e 'type == "object" and (.url | type == "string" and . != "")' <<< "$repository" > /dev/null; then
    echo "- repository.url: passed" >> "$REPORT"
  elif jq -e 'type == "string"' <<< "$repository" > /dev/null; then
    fail "$pkg" repository.url "the packed package.json's repository is the string $repository: write it as an object, \"repository\": {\"type\": \"git\", \"url\": \"https://<host>/<owner>/<repo>\"}, since npm provenance validates repository.url"
  else
    fail "$pkg" repository.url "the packed package.json's repository is $repository, with no repository.url: npm provenance requires repository.url to name the repository the package is published from, so set \"repository\": {\"type\": \"git\", \"url\": \"https://<host>/<owner>/<repo>\"}"
  fi
}

check_cli() {
  local pkg=$1 manifest=$2 checker=$3 installed=$4 install_error=$5 name
  if ! jq -e '.bin | . != null and . != {} and . != ""' <<< "$manifest" > /dev/null; then
    echo "- checkInstall: skipped, the package has no bin" >> "$REPORT"
    return
  fi
  if [[ -n "$install_error" ]]; then
    fail "$pkg" "npm install of the tarballs" "$install_error"
    return
  fi
  name=$(jq -r .name <<< "$manifest")
  check "$pkg" checkInstall node "$checker/check-install.mjs" "$installed/node_modules/$name"
}

check_package() {
  local dir=$1 checker=$2 installed=$3 install_error=$4 pkg=${pkg_of[$1]} tgz files manifest profile out
  printf '## %s\n\n' "$pkg" >> "$REPORT"
  if [[ -n "${pack_error_of[$dir]:-}" ]]; then
    fail "$pkg" "pnpm pack" "${pack_error_of[$dir]}"
    return
  fi
  tgz=${tgz_of[$dir]}

  if ! files=$(tar -tzf "$tgz" 2>&1) || ! manifest=$(tar -xOzf "$tgz" package/package.json 2>&1); then
    fail "$pkg" "reading the tarball" "${manifest:-$files}"
    return
  fi
  if ! out=$(jq -e . <<< "$manifest" 2>&1 > /dev/null); then
    fail "$pkg" "reading the tarball" "package/package.json is not JSON: $out"
    return
  fi

  check_repository "$pkg" "$manifest"

  check "$pkg" publint pnpm dlx "$PUBLINT" run "$tgz" --strict

  if grep -qE '\.d\.[cm]?ts$' <<< "$files"; then
    # ESM-only packages have no CommonJS entry for attw's node16-cjs check to resolve.
    if jq -e '.type == "module" and ((.exports // {}) | [.. | objects | has("require")] | any | not)' <<< "$manifest" > /dev/null; then
      profile=esm-only
    else
      profile=node16
    fi
    check "$pkg" "attw --profile $profile" pnpm dlx "$ATTW" "$tgz" --profile "$profile"
  else
    echo "- attw: skipped, the tarball has no type declarations" >> "$REPORT"
  fi

  if [[ "$CLI" == true ]]; then
    check_cli "$pkg" "$manifest" "$checker" "$installed" "$install_error"
  fi
}

if ! listing=$(pnpm -r ls --depth -1 --json); then
  echo "::error title=check-package::pnpm -r ls failed in $PWD"
  exit 1
fi
if ! paths=$(jq -r '.[] | select(.private != true) | .path' <<< "$listing"); then
  echo "::error title=check-package::could not read the package list pnpm -r ls printed in $PWD"
  exit 1
fi
if [[ -z "$paths" ]]; then
  echo "::error title=check-package::no publishable package in $PWD: every workspace package is private"
  exit 1
fi
mapfile -t dirs <<< "$paths"

for dir in "${dirs[@]}"; do
  echo "::group::pnpm pack $dir"
  pack_package "$dir"
  echo "::endgroup::"
done

checker='' installed='' cli_install_error=''
if [[ "$CLI" == true ]]; then
  checker=$(mktemp -d -p "$PACKS")
  cp "$CHECK_INSTALL" "$checker/"
  if ! out=$("${npm_install[@]}" --prefix "$checker" "$AGENTCLI" 2>&1); then
    echo "::error title=check-package::could not install $AGENTCLI for the CLI check: $out"
    exit 1
  fi
  installed=$(mktemp -d -p "$PACKS")
  if [[ -f .npmrc ]]; then
    cp .npmrc "$installed/"
  fi
  if (( ${#tgz_of[@]} > 0 )) && ! out=$("${npm_install[@]}" --prefix "$installed" "${tgz_of[@]}" 2>&1); then
    cli_install_error=$out
  fi
fi

for dir in "${dirs[@]}"; do
  echo "::group::$dir"
  check_package "$dir" "$checker" "$installed" "$cli_install_error"
  echo >> "$REPORT"
  echo "::endgroup::"
done

cat "$REPORT" >> "$GITHUB_STEP_SUMMARY"
exit "$failed"
