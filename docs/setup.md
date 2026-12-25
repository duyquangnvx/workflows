# Set up a Consumer

How a repo becomes a Consumer of these workflows. The Consumer's agent does the [steps in the repo](#in-the-repo) itself, in order, then the user and the [setup check](#check-the-setup) finish the [steps outside it](#outside-the-repo).

## In the repo

### 1. Use pnpm 11.1.3 or later

Name an exact version, 11.1.3 or later, in the root `package.json`'s `packageManager`. From there on `pnpm publish` does Trusted Publishing itself, even with [a token configured](https://github.com/pnpm/pnpm/releases/tag/v11.0.7) or [an `.npmrc` from `actions/setup-node`](https://github.com/pnpm/pnpm/releases/tag/v11.1.3).

Done when: the setup check reports `pnpm version` as `ok`.

### 2. Check packages on pull requests

Add the caller workflow for [`check-package`](check-package.md), with its [inputs](check-package.md#inputs) for a project outside the repository root or an Agent CLI:

```yaml
# .github/workflows/check.yml
name: check

on:
  pull_request:

concurrency:
  group: check-${{ github.ref }}
  cancel-in-progress: true

permissions:
  contents: read

jobs:
  check-package:
    uses: duyquangnvx/workflows/.github/workflows/check-package.yml@v1
```

Done when: its `check-package` job passes on a pull request.

### 3. Add Changesets

Run `pnpm add -Dw @changesets/cli@^3`, then `pnpm changeset init`. In `.changeset/config.json`, set `baseBranch` to the Trunk and, for public scoped packages, `"access": "public"`.

Done when: the setup check reports `Changesets config` as `ok`, and the report's first line names the Trunk.

### 4. Keep registries in the project's `.npmrc`

Keep registry mappings, such as `@scope:registry=`, in the project's `.npmrc`: with pnpm, Changesets asks that registry whether a version is already published. A `publishConfig.registry` must name the same one (npmjs.org when the `.npmrc` maps none); an Agent CLI's stays, because agentcli builds its Setup Line from it. Keep tokens out: pnpm reads no environment variables in this file.

Done when: the setup check reports `.npmrc registries` as `ok` or `n/a`.

### 5. Release on push

Add the caller workflow for [`release`](release.md):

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
```

When the Trunk is not `main`, list it under `branches` instead and pass it as `trunk`. When a ruleset requires checks on the Trunk, also pass [`version-pr-token`](release.md#inputs), without which the Version PR runs none:

```yaml
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
```

Otherwise leave it out: the Version PR only bumps versions and changelogs, and the changes it releases passed `check-package` on their own pull requests.

Done when: the setup check reports `release caller`, `release caller settings` and `checks on the Version PR` as `ok`.

### 6. Point `AGENTS.md` at the Conventions

In `AGENTS.md`, replace any release section with a few lines that say to write a Changeset for each user-visible change and link to the [Conventions](https://github.com/duyquangnvx/workflows#conventions).

Done when: `AGENTS.md` has no release instructions beyond those lines, and they link to the Conventions.

## Outside the repo

With the caller workflows in place:

1. [Apply the missing GitHub settings](#apply-the-missing-settings).
2. The user publishes the first version of each package npm does not have yet, with the commands `--apply` prints.
3. The user [adds the Trusted Publishers](#add-the-trusted-publishers).

## Check the setup

Run [`scripts/setup-consumer.sh`](../scripts/setup-consumer.sh) at `v1` in the Consumer's checkout. It reports each step, with what to do about a `missing` one, and changes nothing without `--apply`; `--help` says what it needs, reads and exits with.

```sh
bash <(gh api 'repos/duyquangnvx/workflows/contents/scripts/setup-consumer.sh?ref=v1' -H 'Accept: application/vnd.github.raw')
```

It exits 0 only when every step is `ok` or `n/a`, so a Consumer can list it under its `## Verify`.

### Apply the missing settings

Add `--apply` to that command. An agent asks the user before running it, and runs it without a token, which should reach neither the agent nor the shell history. When the release caller passes `version-pr-token`, the user makes [that token](release.md#inputs) and runs this line, which waits for it to be pasted, then Enter:

```sh
read -rs TOKEN && printf %s "$TOKEN" | bash <(gh api 'repos/duyquangnvx/workflows/contents/scripts/setup-consumer.sh?ref=v1' -H 'Accept: application/vnd.github.raw') --apply
```

### Add the Trusted Publishers

After `npm login`, the user runs the line the report prints for each package, in a terminal, where npm asks for the one-time password:

```sh
npm trust github <package> --file <release caller> --repo <owner/name> [--env release] --allow-publish --yes --force
```

`--force` is there because npm refuses to run in a project whose `devEngines` names pnpm.

It names the release caller, not this repo's `release.yml`, as [ADR 0001](adr/0001-release-with-changesets-from-ci.md#consequences) says. A new Trusted Publisher expires unless it publishes within 2 days, so add it when a Release is ready to merge.
