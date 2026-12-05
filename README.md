# workflows

Reusable GitHub Actions workflows that check and release npm packages with [Changesets](https://github.com/changesets/changesets). This README is the single source for the release conventions every repo using them follows; [GLOSSARY.md](GLOSSARY.md) defines the words, and [docs/adr/](docs/adr/) says why.

| Workflow | Runs on | Does |
| --- | --- | --- |
| [`check-package`](.github/workflows/check-package.yml) | pull requests | Packs each Publishable package and checks the tarball with `publint` and `attw` |
| [`release`](.github/workflows/release.yml) | push to the Trunk | Opens the Version PR while Changesets are pending, and publishes what the registry lacks once none are |

The workflows only compose community tools: pnpm, `publint`, `@arethetypeswrong/cli` and Changesets. Their inputs are configuration; there are no hooks for a repo's own steps, which belong in the repo's own jobs.

## Conventions

- Every user-visible change comes with a Changeset in `.changeset/`, written by whoever makes the change, a person or an agent. A refactor or a test-only change needs none.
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

On Node 24, it:

1. Installs with `pnpm install --frozen-lockfile`, using the pnpm version the project's `packageManager` names.
2. Runs the project's root `build` script, if it has one. A monorepo's root `build` builds every package, as `pnpm -r build` does.
3. Packs each Publishable package with `pnpm pack`.
4. Runs `publint --strict` on each tarball.
5. Runs `attw` on each tarball that holds type declarations: with profile `esm-only` for a package whose `type` is `module` and whose `exports` have no `require` condition, and `node16` otherwise. `node10` resolution is never checked.

It fails when no package is publishable, and when packing or any check fails on any package. The job summary names each package and each check's result, with the tool's message for a failure.

## `release`

Call it from a workflow that runs on push to the Trunk:

```yaml
# .github/workflows/release.yml
name: release

on:
  push:
    branches: [main]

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
| `trunk` | `main` | The Trunk. A run on another branch fails, and so does one whose `.changeset/config.json` names another `baseBranch`. |
| `environment` | none | GitHub Environment the publish job runs in, such as `release`. |

| Secret | Meaning |
| --- | --- |
| `version-pr-token` | Token that opens the Version PR. A PR opened with the default `GITHUB_TOKEN` triggers no workflows, so its checks never run and a ruleset that requires them blocks the merge. Use a fine-grained token or a GitHub App token with `contents: write` and `pull-requests: write`. |

Its jobs run [Changesets' own sub-actions](https://github.com/changesets/action), on Node 24 with the project's pnpm:

1. `select-mode`: `version` while a Changeset is pending, `publish` while the registry lacks the current version of a Publishable package, `none` otherwise.
2. `version`: opens or updates the Version PR, titled `chore: version packages`.
3. `pack`: runs the root `build` script, if any, and packs what the registry lacks.
4. `publish`, in the Environment: publishes those tarballs through Trusted Publishing, then pushes each Release's tag and creates a GitHub Release for it, with its changelog section as the notes. It then fails if origin lacks a tag at the published commit: Changesets only warns when it cannot push one, and a later run does not retry it, so push it with `git push origin <tag>` from that commit.

A run with nothing to release ends after `select-mode`, without asking the Environment's reviewer. After a failed publish, use **Re-run all jobs**: it plans again and publishes only what the registry still lacks. **Re-run failed jobs** reuses the old plan, whose already-published versions fail on any registry but npmjs.org, because Changesets recognises only npmjs.org's wording for them.

## Consumer setup

The project uses pnpm 11.1.3 or later. `pnpm publish` does Trusted Publishing itself, preferring it to a configured token since [11.0.7](https://github.com/pnpm/pnpm/releases/tag/v11.0.7) and alongside an `.npmrc` written by `actions/setup-node` since [11.1.3](https://github.com/pnpm/pnpm/releases/tag/v11.1.3).

1. Add the caller workflow for `check-package` above.
2. Add Changesets: `pnpm add -Dw @changesets/cli@^3`, then `pnpm changeset init`. In `.changeset/config.json`, set `"access": "public"` for public scoped packages.
3. Keep registry mappings, such as `@scope:registry=`, in the project's `.npmrc`, not in `publishConfig.registry`: with pnpm, Changesets asks the `.npmrc` registry whether a version is already published. Keep tokens out of the project's `.npmrc`, which pnpm reads no environment variables in.
4. In the repository's settings, under Actions > General, allow GitHub Actions to create and approve pull requests.
5. Add the caller workflow for `release` above. In a public repo, create the GitHub Environment `release` with yourself as required reviewer, and pass `environment: release`. GitHub Free gives a private repo no Environments, so there the Version PR merge is the only gate.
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
- Every fixture also runs through the [setup](.github/actions/setup/action.yml) and [check-package](.github/actions/check-package/action.yml) actions the workflow is made of, with the expected outcome and the report lines it must contain. A fixture in `fixtures/broken/` must fail with its fault named. A reusable workflow's failure fails its caller's run, so the expected failures run through the action, where `continue-on-error` can catch them.
- `fixtures/release/pair` goes through `release`'s sub-actions against a [Verdaccio](https://verdaccio.org) registry in a service container, never npmjs.org, as a repository of its own whose origin is a throwaway local one. It must publish the bumped package and the unpublished one at their versions, tag both, and then find nothing left to release; a forced rerun of `pack` and `publish`, planning again, must succeed and publish nothing. The publish action pushes tags through the GitHub API, which would tag this repository, so the self-test pushes them to the throwaway origin itself.

The self-test runs the actions and sub-actions, not `release.yml` itself: its job conditions, permissions, Environment and the `version` sub-action are checked only by `actionlint` and a consumer's first Release.

The [`lint`](.github/workflows/lint.yml) workflow runs [`actionlint`](https://github.com/rhysd/actionlint) on every pull request; run it locally before pushing.
