# workflows

Reusable GitHub Actions workflows that check and release npm packages with [Changesets](https://github.com/changesets/changesets). This README is the single source for the release conventions every repo using them follows; [GLOSSARY.md](GLOSSARY.md) defines the words, and [docs/adr/](docs/adr/) says why.

| Workflow | Runs on | Does |
| --- | --- | --- |
| [`check-package`](.github/workflows/check-package.yml) | pull requests | Packs each Publishable package and checks the tarball with `publint` and `attw` |
| [`release`](.github/workflows/release.yml) | push to the Trunk | Opens the Version PR while Changesets are pending, and publishes what the registry lacks once none are |

The workflows only compose community tools: pnpm, `publint`, `@arethetypeswrong/cli` and Changesets. Their inputs are configuration; there are no hooks for a repo's own steps, which belong in the repo's own jobs.

## Conventions

- Every user-visible change comes with a Changeset in `.changeset/`, written by whoever makes the change, a person or an agent. A refactor or a test-only change needs none.
- A Changeset for a breaking change, a `major` bump or a `minor` one below 1.0, says in its text how to upgrade: the generated CHANGELOG has no separate upgrade section, and agents read the CHANGELOG to upgrade.
- Each package versions on its own. A Release is tagged `<pkg>@X.Y.Z` in a repo with several Publishable packages, and `vX.Y.Z` in a single-package repo.
- On the Trunk, CI keeps a Version PR open that applies the pending Changesets. Merging it approves the Release; CI then publishes what the registry lacks, so rerunning a failed publish finishes it safely.
- npmjs.org publishes through npm Trusted Publishing, with provenance on public repos. A public repo also gates the publish job with a GitHub Environment `release` that has a required reviewer.
- A Maintenance release runs from branch `release/<line>` onto dist-tag `release-<line>`. A Prerelease runs from branch `next`, in Changesets pre mode, onto dist-tag `beta`.
- When CI is down, release locally: `changeset version`, commit, then `changeset publish` (with `--otp` for npmjs.org).

## `check-package`

Call it from a workflow that runs on pull requests:

```yaml
# .github/workflows/check.yml
name: check

on:
  pull_request:

permissions:
  contents: read

jobs:
  check-package:
    uses: duyquangnvx/workflows/.github/workflows/check-package.yml@v1
```

| Input | Default | Meaning |
| --- | --- | --- |
| `working-directory` | `.` | Directory of the pnpm project, relative to the repository root |
| `cli` | `false` | Turns on the CLI check, step 7 below; the [action's `cli` input](.github/actions/check-package/action.yml) defines it |

On Node 24, it:

1. Installs with `pnpm install --frozen-lockfile`, using the pnpm version the project's `packageManager` names.
2. Runs the project's root `build` script, if it has one. A monorepo's root `build` builds every package, as `pnpm -r build` does.
3. Packs each Publishable package with `pnpm pack`.
4. Checks that each tarball's `package.json` has `repository` as an object with a non-empty `url`; a string, such as `github:owner/repo`, which pnpm 10 packs as it is, fails. npm rejects a publish with provenance, as `release` makes on a public repo, whose `repository.url` does not name the repository it runs in, so set `"repository": { "type": "git", "url": "https://github.com/<owner>/<repo>" }`, with `directory` for a package in a monorepo.
5. Runs `publint --strict` on each tarball.
6. Runs `attw` on each tarball that holds type declarations: with profile `esm-only` for a package whose `type` is `module` and whose `exports` have no `require` condition, and `node16` otherwise. `node10` resolution is never checked.
7. With `cli`, installs every tarball together with npm, so a CLI's dependency on a sibling package resolves to that sibling's tarball, and runs [agentcli's `checkInstall`](https://github.com/duyquangnvx/agentcli/blob/main/packages/agentcli/docs/reference/testkit.md#checkinstall) on each package that has a `bin`, as an Agent CLI must pass. A file the bin needs but `files` leaves out fails here, though it runs from source. npm reads the project's `.npmrc`, so a dependency from another registry installs.

It fails when no package is publishable, and when packing or any check fails on any package. The job summary names each package and each check's result, with the tool's message for a failure.

## `release`

Call it from a workflow that runs on push to the Trunk, to each Line's `release/<line>` and to `next`:

```yaml
# .github/workflows/release.yml
name: release

on:
  push:
    branches: [main, "release/*", next]

permissions: {}

jobs:
  release:
    uses: duyquangnvx/workflows/.github/workflows/release.yml@v1
    permissions:
      contents: write
      pull-requests: write
      id-token: write
    with:
      environment: release # public repos only
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }} # optional
```

The caller grants every permission a job of `release` uses; each job then takes only its own.

| Input | Default | Meaning |
| --- | --- | --- |
| `trunk` | `main` | The Trunk. A run fails on a branch other than the Trunk, `release/<line>` or `next`, and when `.changeset/config.json` names another `baseBranch`. |
| `environment` | none | GitHub Environment the publish job runs in, such as `release`. |

| Secret | Meaning |
| --- | --- |
| `version-pr-token` | Token that opens the Version PR. A PR opened with the default `GITHUB_TOKEN` triggers no workflows, so its checks never run and a ruleset that requires them blocks the merge. Use a fine-grained token or a GitHub App token with `contents: write` and `pull-requests: write`. |

Its jobs run [Changesets' own sub-actions](https://github.com/changesets/action), on Node 24 with the project's pnpm:

1. `select-mode`: fails when the branch's pre mode is wrong: `next` must be in pre mode with tag `beta`, and the Trunk and `release/<line>` must not be. Then `version` while a Changeset is pending, `publish` while the registry lacks the current version of a Publishable package, `none` otherwise.
2. `version`: opens or updates the Version PR into the branch it ran on, titled `chore: version packages`.
3. `pack`: runs the root `build` script, if any, and packs what the registry lacks. A Line uploads its built working tree instead, without `node_modules`, because Changesets refuses a custom dist-tag for packed tarballs.
4. `publish`, in the Environment: publishes those tarballs through Trusted Publishing, onto `latest` from the Trunk and `beta` from `next`. A Line downloads its built tree and runs `changeset publish --tag release-<line>`. It then pushes each Release's tag and, except on a Line, creates a GitHub Release for it with its changelog section as the notes. Last, it tags each package's current version and pushes every tag at the published commit that origin lacks, failing only when a push fails: Changesets only warns when it cannot push a tag.
5. `repair-tags`, when there is nothing to release: does the same tagging and pushing, so a rerun of a Release whose tags did not reach origin pushes them. It tags the commit it runs on, so a tag can land on a later commit than the Version PR's merge.

Only `pack` runs the project's scripts. Every other job installs and publishes with lifecycle scripts off, so neither its token nor its Trusted Publishing identity reaches them; a `prepublishOnly` or `prepack` script does not run, so build in the root `build` script.

A run with nothing to release runs only `repair-tags` after `select-mode`, without asking the Environment's reviewer. After a failed publish or tag push, use **Re-run all jobs**: it plans again and publishes only what the registry still lacks. **Re-run failed jobs** reuses the old plan, whose already-published versions fail on any registry but npmjs.org, because Changesets recognises only npmjs.org's wording for them.

### Cut a Maintenance release

When the Trunk has moved to a newer Line and an older one needs a fix, release it from that Line's branch. A Line is `major` from 1.0 and `major.minor` below it, so the branch for 1.x is `release/1` and for 0.38.x `release/0.38`.

1. Branch `release/<line>` from the last Release on that Line, such as `git switch -c release/1 @scope/pkg@1.4.2` (or `v1.4.2` in a single-package repo), and push it.
2. Add the branch to your ruleset like the Trunk, if you protect it.
3. Open the fix as a PR into `release/<line>`, with a Changeset. Merging it opens a Version PR into `release/<line>`.
4. Merge the Version PR. Its versions publish to dist-tag `release-<line>`; `latest` stays on the newest Line.
5. The Maintenance release's changelog stays on `release/<line>`. Port the fix to the Trunk with its own PR and Changeset if the newest Line needs it too.

A Line gets no GitHub Release, only its tags: GitHub marks each new Release the repository's latest, so a Maintenance release would take that from the newest Line.

### Run a Prerelease on `next`

1. Branch `next` from the Trunk. On it, run `pnpm changeset pre enter beta`, commit `.changeset/pre.json` and push.
2. Open changes as PRs into `next`, each with a Changeset. Merging one opens a Version PR into `next`, whose versions are Prereleases such as `2.0.0-beta.0`.
3. Merge the Version PR. Its versions publish to dist-tag `beta`; `latest` stays on the Trunk's Release. A package that has never been published gets `latest` from the registry for its first version, even as a Prerelease.
4. To ship the stable Release, branch from `next`, run `pnpm changeset pre exit`, commit, and open that branch as a PR into the Trunk. Merging it opens the Trunk's Version PR, which turns the Prereleases into the stable versions.
5. Delete `next`, or keep it for the next Prerelease: merge the Trunk into it, run `pnpm changeset pre enter beta` if the merge left pre mode, and commit that before pushing, since a push of `next` outside pre mode fails `release`.

## Consumer setup

The project uses pnpm 11.1.3 or later. `pnpm publish` does Trusted Publishing itself, preferring it to a configured token since [11.0.7](https://github.com/pnpm/pnpm/releases/tag/v11.0.7) and alongside an `.npmrc` written by `actions/setup-node` since [11.1.3](https://github.com/pnpm/pnpm/releases/tag/v11.1.3).

1. Add the caller workflow for `check-package` above.
2. Add Changesets: `pnpm add -Dw @changesets/cli@^3`, then `pnpm changeset init`. In `.changeset/config.json`, set `"access": "public"` for public scoped packages.
3. Keep registry mappings, such as `@scope:registry=`, in the project's `.npmrc`: with pnpm, Changesets asks the `.npmrc` registry whether a version is already published. A `publishConfig.registry` may stay only when it names that same registry (npmjs.org when the `.npmrc` maps none), as an Agent CLI's does because agentcli builds its Setup Line from it. Keep tokens out of the project's `.npmrc`, which pnpm reads no environment variables in.
4. In the repository's settings, under Actions > General, allow GitHub Actions to create and approve pull requests.
5. Add the caller workflow for `release` above. In a public repo, create the GitHub Environment `release` with yourself as required reviewer, allow the Trunk, `release/*` and `next` as its deployment branches, and pass `environment: release`. GitHub rejects a publish job from a branch the Environment does not allow, so a Line or a Prerelease would fail to publish. GitHub Free gives a private repo no Environments, so there the Version PR merge is the only gate.
6. On npmjs.com, add a Trusted Publisher to each package, under its Settings:
   - Repository: this repository. Workflow filename: the caller's, such as `release.yml`, not this repository's `release.yml`. npm checks the workflow the run started from, and both it and the called workflow need `id-token: write`.
   - Environment: `release` in a public repo, empty otherwise.
   - Allow `npm publish`, not only `npm stage publish`.
   - npm does not validate a Trusted Publisher when it is saved, so a mistake shows only as a failed publish. A new Trusted Publisher expires unless it publishes within 2 days, so add it when a Release is ready to merge.
   - A package npm does not have yet can't take a Trusted Publisher: publish its first version by hand.
7. In `AGENTS.md`, replace any release section with a few lines that say to write a Changeset for each user-visible change and link here.

Pin `@v1`. A change that breaks a caller moves to `@v2`.

## Developing

The [`self-test`](.github/workflows/self-test.yml) workflow runs on every pull request against the packages under [`fixtures/`](fixtures/):

- `fixtures/good/` must pass `check-package`, called through the reusable workflow as a consumer calls it.
- `fixtures/good/agent-cli`, an Agent CLI built on agentcli that depends on an unpublished sibling library with no `bin`, and `fixtures/broken/cli-fails`, a CLI whose bin imports a file `files` leaves out, run with `cli` on; `cli-fails` also runs with it off, where it passes.
- Every fixture also runs through the [setup](.github/actions/setup/action.yml) and [check-package](.github/actions/check-package/action.yml) actions the workflow is made of, with the expected outcome and the report lines it must contain. A fixture in `fixtures/broken/` must fail with its fault named. A reusable workflow's failure fails its caller's run, so the expected failures run through the action, where `continue-on-error` can catch them.
- `fixtures/release/pair` goes through `release`'s sub-actions against a [Verdaccio](https://verdaccio.org) registry in a service container, never npmjs.org, as a repository of its own whose origin is a throwaway local one. It must publish the bumped package and the unpublished one at their versions, tag both, and then find nothing left to release. With a tag lost from origin, `push-tags` must fail while origin rejects tag pushes and then push it back. A forced rerun of `pack` and `publish`, planning again, must succeed and publish nothing. The publish action pushes tags through the GitHub API, which would tag this repository, so the self-test leaves that to `push-tags`.
- `fixtures/release/branches` has a build, an install script and a `prepublishOnly` that fails. It goes the same way through a Maintenance release, in [`self-test-line`](.github/workflows/self-test-line.yml), which builds, uploads the built tree, installs again from a clean tree with scripts off, downloads it, and must publish the built file onto `release-1`, leaving `latest` on 2.0.0. It also goes through a Prerelease, in [`self-test-prerelease`](.github/workflows/self-test-prerelease.yml), which must land on `beta` and leave `latest` on 1.0.0, and then leaves pre mode, merges into the Trunk and must publish the stable version onto `latest`, leaving `beta` alone. That one also checks the pre mode rules on each kind of branch. Each is a workflow of its own because `select-mode` uploads its plan under a name only one job per run can use.

The self-test runs the actions and sub-actions, not `release.yml` itself: its job conditions, permissions, Environment and the `version` sub-action are checked only by `actionlint` and a consumer's first Release.

`bash scripts/check.sh`, which needs Docker, runs [`actionlint`](https://github.com/rhysd/actionlint) on the workflows, [`shellcheck`](https://www.shellcheck.net) on every `.sh`, and [`zizmor`](https://docs.zizmor.sh) on the workflows and actions, and fails when a composite action has a multi-line `run:`, which neither linter reads: its script belongs in a `.sh` beside `action.yml`. The [`lint`](.github/workflows/lint.yml) workflow runs it on every pull request; run it locally before pushing.
