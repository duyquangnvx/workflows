# workflows

Reusable GitHub Actions workflows that check and release npm packages with [Changesets](https://github.com/changesets/changesets). This README is the single source for the release conventions every repo using them follows; [GLOSSARY.md](GLOSSARY.md) defines the words, and [docs/adr/](docs/adr/) says why.

| Workflow | Runs on | Does |
| --- | --- | --- |
| [`check-package`](.github/workflows/check-package.yml) | pull requests | Packs each Publishable package and checks the tarball with `publint` and `attw` |
| `release` | push to the Trunk | Not built yet |

The workflows only compose community tools: pnpm, `publint`, `@arethetypeswrong/cli` and Changesets. Their inputs are configuration; there are no hooks for a repo's own steps, which belong in the repo's own jobs.

## Conventions

- Every user-visible change comes with a Changeset in `.changeset/`, written by whoever makes the change, a person or an agent. A refactor or a test-only change needs none.
- Each package versions on its own. A Release is tagged `<pkg>@X.Y.Z` in a repo with several Publishable packages, and `vX.Y.Z` in a single-package repo.
- On the Trunk, CI keeps a Version PR open that applies the pending Changesets. Merging it approves the Release; CI then publishes what the registry lacks, so a rerun after a failed publish finishes it safely.
- npmjs.org publishes through npm Trusted Publishing, with provenance on public repos. A public repo also gates the publish job with a GitHub Environment `release` that has a required reviewer.
- A Maintenance release runs from branch `release/<line>` onto dist-tag `release-<line>`. A Prerelease runs from branch `next`, in Changesets pre mode, onto dist-tag `beta`.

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

It fails when no package is publishable, and when any check fails on any package. The job summary names each package and each check's result, with the tool's message for a failure, such as `pkg.exports["./util"] is ./lib/util.js but the file does not exist.` from `publint`, or `Import resolved to a CommonJS type declaration file, but an ESM JavaScript file.` from `attw`.

## Consumer setup

1. Add the caller workflow for `check-package` above.
2. Add the Changesets config and the `release` caller workflow. Not documented yet: it comes with the `release` workflow.
3. Name the caller workflow's file as the Trusted Publisher of each package on npmjs.com, and for a public repo the Environment `release`. The caller's file, not this repo's, is what npm checks, and both the caller and the called workflow need `permissions: id-token: write`. npm does not validate the Trusted Publisher when it is saved.
4. In a public repo, add the GitHub Environment `release` with yourself as required reviewer.
5. In `AGENTS.md`, replace any release section with a few lines that say to write a Changeset for each user-visible change and link here.

Pin `@v1`. A change that breaks a caller moves to `@v2`.

## Developing

The [`self-test`](.github/workflows/self-test.yml) workflow runs on every pull request against the packages under [`fixtures/`](fixtures/):

- `fixtures/good/` must pass, called through the reusable workflow as a consumer calls it.
- Every fixture also runs through the [action](.github/actions/check-package/action.yml) that holds the workflow's steps, with the expected outcome and the report lines it must contain. A fixture in `fixtures/broken/` must fail with its fault named. A reusable workflow's failure fails its caller's run, so the expected failures run through the action, where `continue-on-error` can catch them.

Lint workflows with [`actionlint`](https://github.com/rhysd/actionlint) before pushing.
