# workflows

Reusable GitHub Actions workflows that check and release npm packages with [Changesets](https://github.com/changesets/changesets). This README is the single source for the release conventions every Consumer follows; [GLOSSARY.md](GLOSSARY.md) defines the words, and [docs/adr/](docs/adr/) says why.

| Workflow | Runs on | Does |
| --- | --- | --- |
| [`check-package`](docs/check-package.md) | pull requests | Packs each Publishable package and checks the tarball with `publint` and `attw` |
| [`release`](docs/release.md) | push to the Trunk | Opens the Version PR while Changesets are pending, and publishes what the registry lacks once none are |

The workflows only compose community tools: pnpm, `publint`, `@arethetypeswrong/cli` and Changesets. Their inputs are configuration; there are no hooks for a repo's own steps, which belong in the repo's own jobs.

## Start

A new Consumer follows [docs/setup.md](docs/setup.md). It pins `@v1`; a change that breaks a caller workflow moves to `@v2`. [docs/developing.md](docs/developing.md) is for changing this repo.

## Conventions

- Every user-visible change comes with a Changeset in `.changeset/`, written by whoever makes the change, a person or an agent. A change that releases nothing, such as a refactor or a test-only change, comes with an empty Changeset (`pnpm changeset --empty`).
- A Changeset for a breaking change, a `major` bump or a `minor` one below 1.0, says in its text how to upgrade: the generated CHANGELOG has no separate upgrade section, and agents read the CHANGELOG to upgrade.
- Each package versions on its own. A Release is tagged `<pkg>@X.Y.Z` in a repo with several Publishable packages, and `vX.Y.Z` in a single-package repo.
- On the Trunk, CI keeps a Version PR open that applies the pending Changesets. Merging it approves the Release; CI then publishes what the registry lacks, so rerunning a failed publish finishes it safely.
- npmjs.org publishes through npm Trusted Publishing, with provenance on public repos. A public repo also gates the publish job with a GitHub Environment `release` that has a required reviewer.
- A Maintenance release runs from branch `release/<line>` onto dist-tag `release-<line>`. A Prerelease runs from branch `next`, in Changesets pre mode, onto dist-tag `beta`. [docs/release.md](docs/release.md#cut-a-maintenance-release) says how to run each.
- When CI is down, release locally: `changeset version`, commit, then `changeset publish` (with `--otp` for npmjs.org).
