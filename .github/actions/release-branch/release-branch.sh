#!/usr/bin/env bash
set -euo pipefail
fail() {
  echo "::error title=release::$1"
  exit 1
}

dist_tag=
pack_tarballs=true
publish_script=
github_releases=true
if [[ "$BRANCH" == "$TRUNK" ]]; then
  kind=trunk
elif [[ "$BRANCH" =~ ^release/(0\.[0-9]+|[1-9][0-9]*)$ ]]; then
  kind=line
  dist_tag="release-${BASH_REMATCH[1]}"
  pack_tarballs=false
  publish_script="pnpm exec changeset publish --tag $dist_tag"
  github_releases=false
elif [[ "$BRANCH" == next ]]; then
  kind=next
else
  fail "release runs on the Trunk $TRUNK, release/<line> or next, not on $BRANCH"
fi

base=$(jq -er '.baseBranch // "main"' .changeset/config.json) \
  || fail "cannot read .changeset/config.json: is Changesets set up?"
[[ "$base" == "$TRUNK" ]] \
  || fail ".changeset/config.json baseBranch is $base, but the Trunk input is $TRUNK"

pre_mode=none
pre_tag=
if [[ -f .changeset/pre.json ]]; then
  pre_mode=$(jq -er .mode .changeset/pre.json) || fail "cannot read .changeset/pre.json"
  pre_tag=$(jq -er .tag .changeset/pre.json) || fail "cannot read .changeset/pre.json"
fi
if [[ "$kind" == next ]]; then
  [[ "$pre_mode" == pre && "$pre_tag" == beta ]] \
    || fail "next must be in pre mode with tag beta: run pnpm changeset pre enter beta on next"
elif [[ "$pre_mode" == pre ]]; then
  fail "$BRANCH must not be in pre mode: Prereleases run on next"
fi

echo "$BRANCH releases as $kind${dist_tag:+ onto dist-tag $dist_tag}"
{
  echo "kind=$kind"
  echo "dist-tag=$dist_tag"
  echo "pack-tarballs=$pack_tarballs"
  echo "publish-script=$publish_script"
  echo "github-releases=$github_releases"
} >> "$GITHUB_OUTPUT"
