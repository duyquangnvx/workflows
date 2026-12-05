#!/usr/bin/env bash
set -euo pipefail
if [[ -n "$TOKEN" ]]; then
  basic=$(printf 'x-access-token:%s' "$TOKEN" | base64 | tr -d '\n')
  echo "::add-mask::$basic"
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0=http.https://github.com/.extraheader
  export GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $basic"
fi
if ! git config user.email > /dev/null; then
  export GIT_COMMITTER_NAME="github-actions[bot]"
  export GIT_COMMITTER_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"
fi

report=$(mktemp)
CHANGESETS_OUTPUT="$report" pnpm exec changeset git-tag
if ! created=$(jq -r 'select(.type == "git-tag") | .tag' "$report"); then
  echo "::error title=push-tags::cannot read the tags changeset git-tag reported in $report"
  exit 1
fi
# changeset git-tag reports a tag even when git tag failed to create it.
while IFS= read -r tag; do
  [[ -z "$tag" ]] && continue
  if ! git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
    echo "::error title=push-tags::changeset git-tag could not create $tag"
    exit 1
  fi
done <<< "$created"

on_origin() {
  local status=0
  git ls-remote --exit-code --tags origin "refs/tags/$1" > /dev/null || status=$?
  case $status in
    0) return 0 ;;
    # git ls-remote --exit-code exits 2 when no ref matches.
    2) return 1 ;;
    *)
      echo "::error title=push-tags::git ls-remote origin failed with exit code $status"
      exit 1
      ;;
  esac
}

tags=$(git tag --points-at HEAD)
if [[ -z "$tags" ]]; then
  echo "No tags at HEAD."
  exit 0
fi
failed=()
while IFS= read -r tag; do
  if on_origin "$tag"; then
    echo "origin has $tag"
  elif git push -q origin "refs/tags/$tag"; then
    echo "pushed $tag"
  elif on_origin "$tag"; then
    echo "origin has $tag"
  else
    failed+=("$tag")
  fi
done <<< "$tags"
if (( ${#failed[@]} > 0 )); then
  echo "::error title=push-tags::could not push ${failed[*]} to origin; push them from this commit with git push origin <tag>"
  exit 1
fi
