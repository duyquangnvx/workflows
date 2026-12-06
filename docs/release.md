# `release`

The [`release`](../.github/workflows/release.yml) workflow keeps the Version PR open while Changesets are pending, and publishes what the registry lacks once none are. A Consumer calls it from the caller workflow in [setup](setup.md#5-release-on-push), on push to the Trunk, to each Line's `release/<line>` and to `next`.

## Inputs

| Input | Default | Meaning |
| --- | --- | --- |
| `trunk` | `main` | The Trunk. A run fails on a branch other than the Trunk, `release/<line>` or `next`, and when `.changeset/config.json` names another `baseBranch`. |
| `environment` | none | GitHub Environment the publish job runs in, such as `release`. |

| Secret | Meaning |
| --- | --- |
| `version-pr-token` | Token that opens the Version PR. A PR opened with the default `GITHUB_TOKEN` triggers no workflows, so its checks never run and a ruleset that requires them blocks the merge. Use a fine-grained token or a GitHub App token with `contents: write` and `pull-requests: write`. |

## Jobs

Its jobs run [Changesets' own sub-actions](https://github.com/changesets/action), on Node 24 with the project's pnpm:

1. `select-mode`: fails when the branch's pre mode is wrong: `next` must be in pre mode with tag `beta`, and the Trunk and `release/<line>` must not be. Then `version` while a Changeset is pending, `publish` while the registry lacks the current version of a Publishable package, `none` otherwise.
2. `version`: opens or updates the Version PR into the branch it ran on, titled `chore: version packages`. It checks out the full history, so a changelog generator such as `@changesets/changelog-github` finds the commit that added each Changeset without fetching, which a private repo's checkout without credentials could not.
3. `pack`: runs the root `build` script, if any, and packs what the registry lacks. A Line uploads its built working tree instead, without `node_modules`, because Changesets refuses a custom dist-tag for packed tarballs.
4. `publish`, in the Environment: publishes those tarballs through Trusted Publishing, onto `latest` from the Trunk and `beta` from `next`. A Line downloads its built tree and runs `changeset publish --tag release-<line>`. It then pushes each Release's tag and, except on a Line, creates a GitHub Release for it with its changelog section as the notes. Last, it tags each package's current version and pushes every tag at the published commit that origin lacks, failing only when a push fails: Changesets only warns when it cannot push a tag.
5. `repair-tags`, when there is nothing to release: does the same tagging and pushing, so a rerun of a Release whose tags did not reach origin pushes them. It tags the commit it runs on, so a tag can land on a later commit than the Version PR's merge.

Only `pack` runs the project's scripts. Every other job installs and publishes with lifecycle scripts off, so neither its token nor its Trusted Publishing identity reaches them; a `prepublishOnly` or `prepack` script does not run, so build in the root `build` script.

## Reruns

A run with nothing to release runs only `repair-tags` after `select-mode`, without asking the Environment's reviewer. After a failed publish or tag push, use **Re-run all jobs**: it plans again and publishes only what the registry still lacks. **Re-run failed jobs** reuses the old plan, whose already-published versions fail on any registry but npmjs.org, because Changesets recognises only npmjs.org's wording for them.

`publish` failing with `No artifacts found for ID` right after `pack` uploaded it is transient: GitHub can list a new artifact up to about a second late, and Changesets does not retry ([actions/download-artifact#505](https://github.com/actions/download-artifact/issues/505)). Use **Re-run all jobs**.

## Cut a Maintenance release

When the Trunk has moved to a newer Line and an older one needs a fix, release it from that Line's branch. A Line is `major` from 1.0 and `major.minor` below it, so the branch for 1.x is `release/1` and for 0.38.x `release/0.38`.

1. Branch `release/<line>` from the last Release on that Line, such as `git switch -c release/1 @scope/pkg@1.4.2` (or `v1.4.2` in a single-package repo), and push it.
2. Add the branch to your ruleset like the Trunk, if you protect it.
3. Open the fix as a PR into `release/<line>`, with a Changeset. Merging it opens a Version PR into `release/<line>`.
4. Merge the Version PR. Its versions publish to dist-tag `release-<line>`; `latest` stays on the newest Line.
5. The Maintenance release's changelog stays on `release/<line>`. Port the fix to the Trunk with its own PR and Changeset if the newest Line needs it too.

A Line gets no GitHub Release, only its tags: GitHub marks each new Release the repository's latest, so a Maintenance release would take that from the newest Line.

## Run a Prerelease on `next`

1. Branch `next` from the Trunk. On it, run `pnpm changeset pre enter beta`, commit `.changeset/pre.json` and push.
2. Open changes as PRs into `next`, each with a Changeset. Merging one opens a Version PR into `next`, whose versions are Prereleases such as `2.0.0-beta.0`.
3. Merge the Version PR. Its versions publish to dist-tag `beta`; `latest` stays on the Trunk's Release. A package that has never been published gets `latest` from the registry for its first version, even as a Prerelease.
4. To ship the stable Release, branch from `next`, run `pnpm changeset pre exit`, commit, and open that branch as a PR into the Trunk. Merging it opens the Trunk's Version PR, which turns the Prereleases into the stable versions.
5. Delete `next`, or keep it for the next Prerelease: merge the Trunk into it, run `pnpm changeset pre enter beta` if the merge left pre mode, and commit that before pushing, since a push of `next` outside pre mode fails `release`.
