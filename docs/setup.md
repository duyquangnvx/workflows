# Set up a Consumer

How a repo becomes a Consumer of these workflows. The Consumer's agent does the [steps in the repo](#in-the-repo) itself, in order, each ending on a "done when" it can check. The [steps outside the repo](#outside-the-repo) change settings on GitHub and npmjs.com, and the [setup check](#check-the-setup) reports which of them are still missing.

## In the repo

### 1. Use pnpm 11.1.3 or later

`pnpm publish` does Trusted Publishing itself, preferring it to a configured token since [11.0.7](https://github.com/pnpm/pnpm/releases/tag/v11.0.7) and alongside an `.npmrc` written by `actions/setup-node` since [11.1.3](https://github.com/pnpm/pnpm/releases/tag/v11.1.3).

Done when: the root `package.json`'s `packageManager` names `pnpm@11.1.3` or a later version.

### 2. Check packages on pull requests

Add the caller workflow for [`check-package`](check-package.md):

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

Pass `with:` [inputs](check-package.md#inputs) for a project outside the repository root or for an Agent CLI. A failed check names the package and what it wants, such as the `repository` object of [step 4](check-package.md#steps).

Done when: the file exists, and its `check-package` job passes on a pull request.

### 3. Add Changesets

Run `pnpm add -Dw @changesets/cli@^3`, then `pnpm changeset init`. In `.changeset/config.json`, set `"access": "public"` for public scoped packages.

Done when: `.changeset/config.json` exists, its `baseBranch` is the Trunk (`release` fails otherwise, as its [`trunk` input](release.md#inputs) says), and its `access` is `public` when the repo publishes public scoped packages.

### 4. Keep registries in the project's `.npmrc`

Keep registry mappings, such as `@scope:registry=`, in the project's `.npmrc`: with pnpm, Changesets asks the `.npmrc` registry whether a version is already published. A `publishConfig.registry` may stay only when it names that same registry (npmjs.org when the `.npmrc` maps none), as an Agent CLI's does because agentcli builds its Setup Line from it. Keep tokens out of the project's `.npmrc`, which pnpm reads no environment variables in.

Done when: every registry a package publishes to is mapped in the project's `.npmrc`, the `.npmrc` holds no token, and no `publishConfig.registry` names a registry other than the `.npmrc`'s.

### 5. Release on push

Add the caller workflow for [`release`](release.md). It runs on push to the Trunk, to each Line's `release/<line>` and to `next`:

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

The caller grants every permission a job of `release` uses; each job then takes only its own. Pass `trunk` when the Trunk is not `main`, and list it under `branches` instead. When a ruleset requires checks on the Trunk, also pass [`version-pr-token`](release.md#inputs), so they run on the Version PR:

```yaml
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }}
```

Without it the Version PR runs no checks; the changes it releases passed `check-package` on their own pull requests, and it only bumps versions and changelogs.

Done when: the [setup check](#check-the-setup) reports `release caller`, `release caller settings` and `checks on the Version PR` as `ok`.

### 6. Point `AGENTS.md` at the Conventions

In `AGENTS.md`, replace any release section with a few lines that say to write a Changeset for each user-visible change and link to the [Conventions](https://github.com/duyquangnvx/workflows#conventions).

Done when: `AGENTS.md` has no release instructions beyond those lines, and they link to the Conventions.

## Outside the repo

Each needs the caller workflows above in place.

1. On GitHub: let Actions create and approve pull requests, give a public repo the Environment `release`, and, when the release caller passes `version-pr-token`, save the secret `VERSION_PR_TOKEN`, which [`--apply`](#apply-the-missing-settings) does.
2. On npmjs.com: give each Publishable package a Trusted Publisher naming the Consumer, its release caller and, in a public repo, the Environment `release`: the user runs the [line the report prints](#add-the-trusted-publishers).
3. A package npm does not have yet can't take a Trusted Publisher: the user publishes its first version by hand, with the commands [`--apply`](#apply-the-missing-settings) prints.

## Check the setup

[`scripts/setup-consumer.sh`](../scripts/setup-consumer.sh), run from inside the Consumer's checkout, reports each step as `ok`, `missing`, `unknown` or `n/a`, with what to do, and changes nothing on GitHub or npm unless given [`--apply`](#apply-the-missing-settings). Fetch and run it at `v1`:

```sh
bash <(gh api 'repos/duyquangnvx/workflows/contents/scripts/setup-consumer.sh?ref=v1' -H 'Accept: application/vnd.github.raw')
```

It needs `gh` logged in, `git`, `node`, `pnpm`, `npm` and `curl`, and reads:

- the caller workflows of [step 2](#2-check-packages-on-pull-requests) and [step 5](#5-release-on-push), in `.github/workflows/`; pass `--workflow <file>` when the release caller is not `release.yml`, the name its Trusted Publishers must give. It parses the release caller with the [`yaml`](https://www.npmjs.com/package/yaml) package, which `npm exec` fetches from the registry;
- the repository, from `origin`: whether a ruleset or branch protection requires checks on the Trunk, when the release caller passes no `version-pr-token`; whether Actions may create and approve pull requests, the Environment `release` with a required reviewer and the Trunk (the `baseBranch` of `.changeset/config.json`), `release/*` and `next` as deployment branches in a public repo, and the secret `VERSION_PR_TOKEN`, by name only, when the release caller passes `version-pr-token` (`n/a` otherwise). All but the first need admin access to the repository;
- each Publishable package, from `pnpm -r ls`: its registry, from its `publishConfig.registry` or else npm's configuration for its scope; whether that registry has it; and if so whether its latest version was published by Trusted Publishing from GitHub Actions. In a public repo the check also fetches that version's provenance and matches the repository and workflow it names against this repository and the release caller. npm shows a package's Trusted Publishers only after a one-time password, so the check reads who published instead, needing no `npm login`: a Trusted Publisher added since the latest version shows as `ok` only after the first Release from CI. The provenance does not name the Environment, and a private repo's check does not check the workflow. A package whose registry is not npmjs.org is `n/a`: Trusted Publishing is npmjs.org's, as [ADR 0001](adr/0001-release-with-changesets-from-ci.md#consequences) says of `@zp/*` on GitLab.

Its exit status, which `--help` lists, is 0 only when every step is `ok` or `n/a`, so a Consumer can list it under its `## Verify`.

### Apply the missing settings

With `--apply`, the script first makes each GitHub step the report would name `missing`, then reports as above. It needs admin access to the repository. An agent asks the user before running it.

- It lets GitHub Actions create and approve pull requests, keeping the repository's default workflow permissions.
- In a public repo, it creates the Environment `release` with the user running `--apply`, the one `gh` is logged in as, for required reviewer, who may approve their own runs, and adds the Trunk, `release/*` and `next` as its deployment branches. GitHub rejects a publish job from a branch the Environment does not allow, so a Line or a Prerelease would fail to publish. To an Environment that exists, it adds only what is missing: a reviewer when it has none, branch policies where it allows every branch or protected branches, and the branches it lacks. GitHub Free gives a private repo no Environments, so there the Version PR merge is the only gate, and the script creates none.
- When the release caller passes `version-pr-token`, it saves the token on stdin as the repository secret `VERSION_PR_TOKEN`: the user makes the token that [`version-pr-token`](release.md#inputs) describes. Without a token on stdin it saves none, and the report still names the secret `missing`.
- At a package npm does not have yet, it stops with exit status 1 before the report, after the steps above, and prints the commands that publish its first version from the Trunk: `npm login`, the root `build` script, then `pnpm publish` from the package's directory, with `--access public` when `.changeset/config.json` says `"access": "public"`. Running `--apply` again after the first publish goes on to the report.

It changes only steps that are missing, so running it again changes nothing. A step it lacks the access to change stays in the report as it was, and a failed request stops it with exit status 2, naming the request.

The token should reach neither the agent nor the shell history, so an agent runs `--apply` without one and, when the release caller passes `version-pr-token`, asks the user to run this line, which waits for the token to be pasted, then Enter:

```sh
read -rs TOKEN && printf %s "$TOKEN" | bash <(gh api 'repos/duyquangnvx/workflows/contents/scripts/setup-consumer.sh?ref=v1' -H 'Accept: application/vnd.github.raw') --apply
```

### Add the Trusted Publishers

The script adds no Trusted Publisher itself, since npm needs the one-time password for that too, asking for it only in a terminal. For each published package without one, the report prints the line that adds it, `npm trust github <package> --file <release caller> --repo <owner/name> [--env release] --allow-publish --yes --force`, which the user runs in their terminal after `npm login`, where npm asks for the password:

- The workflow file is the release caller, as [ADR 0001](adr/0001-release-with-changesets-from-ci.md#consequences) says: npm checks the workflow the run started from, and both it and the called workflow need `id-token: write`. The Environment `release` is given in a public repo only, and `--allow-publish` allows `npm publish`, not only `npm stage publish`.
- `--force` turns npm's refusal to run in a project whose `devEngines` names pnpm into a warning.
- A new Trusted Publisher expires unless it publishes within 2 days, so add it when a Release is ready to merge.
