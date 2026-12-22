# `release`

The [`release`](../.github/workflows/release.yml) workflow keeps the Version PR open while Changesets are pending, and publishes what the registry lacks once none are. A Consumer calls it from the caller workflow in [setup](setup.md#5-release-on-push).

## Inputs

| Input | Default | Meaning |
| --- | --- | --- |
| `trunk` | `main` | The Trunk. A run fails on a branch other than the Trunk, `release/<line>` or `next`, and when `.changeset/config.json` names another `baseBranch`. |
| `environment` | none | GitHub Environment the publish job runs in, such as `release`. |

| Secret | Meaning |
| --- | --- |
| `version-pr-token` | Token that opens the Version PR. A PR opened with the default `GITHUB_TOKEN` triggers no workflows, so a ruleset that requires checks blocks its merge. Use a fine-grained or GitHub App token with `contents: write` and `pull-requests: write`. |

## Jobs

On Node 24, with the project's pnpm:

1. `select-mode`: picks the jobs below. Fails unless `next` is in pre mode with tag `beta` and the other branches are not in pre mode.
2. `version`, while a Changeset is pending: opens or updates the Version PR into the branch it ran on, titled `chore: version packages`, which a rule on PR titles must allow.
3. `pack`, when the registry lacks a version: runs the root `build` script, if any, and packs.
4. `publish`, after `pack`, in the Environment: publishes, pushes tags and creates GitHub Releases.
5. `repair-tags`, when there is nothing to release: pushes tags origin lacks. It tags the commit it runs on, which can be later than the Version PR's merge.

Only `pack` runs the project's scripts, so build in the root `build` script: `prepublishOnly` never runs, and `prepack` does not on a Line.

## Reruns

After a failed publish or tag push, use **Re-run all jobs**: it plans again and publishes only what the registry still lacks. With nothing left to release, it only repairs tags, without asking the Environment's reviewer. **Re-run failed jobs** reuses the old plan, whose already-published versions fail on any registry but npmjs.org, the only one whose wording for them Changesets recognises.

`publish` failing with `No artifacts found for ID` right after `pack` uploaded it is transient ([actions/download-artifact#505](https://github.com/actions/download-artifact/issues/505)): use **Re-run all jobs**.

## Cut a Maintenance release

When an older Line than the Trunk's needs a fix, release it from that Line's branch: `release/1` for 1.x, `release/0.38` for 0.38.x.

1. Branch `release/<line>` from the last Release on that Line, such as `git switch -c release/1 @scope/pkg@1.4.2` (or `v1.4.2` in a single-package repo), and push it.
2. Add the branch to your ruleset like the Trunk, if you protect it.
3. Open the fix as a PR into `release/<line>`, with a Changeset. Merging it opens a Version PR into `release/<line>`.
4. Merge the Version PR. Its versions publish to dist-tag `release-<line>`; `latest` stays on the newest Line.
5. The changelog stays on `release/<line>`. If the newest Line needs the fix too, port it to the Trunk with its own PR and Changeset.

A Line gets tags but no GitHub Release, which GitHub would mark the repository's latest.

## Run a Prerelease on `next`

1. Branch `next` from the Trunk. On it, run `pnpm changeset pre enter beta`, commit `.changeset/pre.json` and push.
2. Open changes as PRs into `next`, each with a Changeset. Merging one opens a Version PR into `next`, whose versions are Prereleases such as `2.0.0-beta.0`.
3. Merge the Version PR. Its versions publish to dist-tag `beta`; `latest` stays on the Trunk's Release, except that the registry gives a package's first ever version `latest`, even a Prerelease.
4. To ship the stable Release, branch from `next`, run `pnpm changeset pre exit`, commit, and open that branch as a PR into the Trunk. Merging it opens the Trunk's Version PR, which turns the Prereleases into the stable versions.
5. Delete `next`, or keep it for the next Prerelease: merge the Trunk into it, run `pnpm changeset pre enter beta` if the merge left pre mode, and commit before pushing, since `release` fails on `next` outside pre mode.
