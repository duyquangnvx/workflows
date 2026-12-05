# Set up a Consumer

How a repo becomes a Consumer of these workflows. The Consumer's agent does the [steps in the repo](#in-the-repo) itself, in order, each ending on a "done when" it can check. The [steps outside the repo](#outside-the-repo) change settings on GitHub and npmjs.com: the setup script makes them with [`--apply`](#apply-the-missing-settings), run by the user, who also makes a never-published package's first publish. The [setup check](#check-the-setup) reports which steps are still missing.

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
    secrets:
      version-pr-token: ${{ secrets.VERSION_PR_TOKEN }} # optional
```

The caller grants every permission a job of `release` uses; each job then takes only its own. Pass `trunk` when the Trunk is not `main`, and list it under `branches` instead.

Done when: the file exists, its `branches` are the Trunk, `release/*` and `next`, it passes `environment: release` exactly when the repo is public, and it passes `version-pr-token`.

### 6. Point `AGENTS.md` at the Conventions

In `AGENTS.md`, replace any release section with a few lines that say to write a Changeset for each user-visible change and link to the [Conventions](https://github.com/duyquangnvx/workflows#conventions).

Done when: `AGENTS.md` has no release instructions beyond those lines, and they link to the Conventions.

## Outside the repo

The [setup check](#check-the-setup) reports each of these. Each needs the caller workflows above in place.

1. On GitHub: let Actions create and approve pull requests, give a public repo the Environment `release`, and save the secret `VERSION_PR_TOKEN`.
2. On npmjs.com: give each Publishable package a Trusted Publisher naming the Consumer, its release caller and, in a public repo, the Environment `release`.
3. A package npm does not have yet can't take a Trusted Publisher: the user publishes its first version by hand. The setup script stops at such a package and prints the commands for it.

The setup script does all but the first publish with [`--apply`](#apply-the-missing-settings).

## Check the setup

[`scripts/setup-consumer.sh`](../scripts/setup-consumer.sh), run from inside the Consumer's checkout, reports each step as `ok`, `missing` or `unknown`, with what to do, and changes nothing on GitHub or npm unless given [`--apply`](#apply-the-missing-settings). Fetch and run it at `v1`:

```sh
bash <(gh api 'repos/duyquangnvx/workflows/contents/scripts/setup-consumer.sh?ref=v1' -H 'Accept: application/vnd.github.raw')
```

It needs `gh` logged in, `git`, `node`, `pnpm` and `npm`, and reads:

- the caller workflows of [step 2](#2-check-packages-on-pull-requests) and [step 5](#5-release-on-push), in `.github/workflows/`; pass `--workflow <file>` when the release caller is not `release.yml`, the name its Trusted Publishers must give;
- the repository, from `origin`: whether Actions may create and approve pull requests, the Environment `release` with a required reviewer and the Trunk (the `baseBranch` of `.changeset/config.json`), `release/*` and `next` as deployment branches in a public repo, and the secret `VERSION_PR_TOKEN`, by name only. These need admin access to the repository;
- each Publishable package, from `pnpm -r ls`: whether its registry has it, and if so whether a Trusted Publisher names this repository, the release caller and, in a public repo, the Environment `release`. npm shows Trusted Publishers only to a logged-in maintainer, so without `npm login` that step is `unknown`.

It exits 0 when every step is `ok`, 1 while one is `missing`, 3 when none is missing but one is `unknown`, and 2 when it cannot run, such as on a usage error or when `gh` cannot read `origin`, so a Consumer can list it under its `## Verify`.

### Apply the missing settings

With `--apply`, the script first makes each step outside the repo that the report would name `missing`, then reports as above. Its GitHub steps need admin access to the repository; its npm steps need the user's `npm login` and npm's one-time password, which npm asks for only in a terminal. So an agent asks the user before `--apply`, and the user runs it in their own terminal, with the [line below](#run---apply).

- It lets GitHub Actions create and approve pull requests, keeping the repository's default workflow permissions.
- In a public repo, it creates the Environment `release` with the user `gh` is logged in as for required reviewer, who may approve their own runs, and adds the Trunk, `release/*` and `next` as its deployment branches. GitHub rejects a publish job from a branch the Environment does not allow, so a Line or a Prerelease would fail to publish. To an Environment that exists, it adds only what is missing: a reviewer when it has none, branch policies where it allows every branch or protected branches, and the branches it lacks. GitHub Free gives a private repo no Environments, so there the Version PR merge is the only gate, and the script creates none.
- It saves the token on stdin as the repository secret `VERSION_PR_TOKEN`: the user makes the token that [`version-pr-token`](release.md#inputs) describes. Without a token on stdin it saves none, and the report still names the secret `missing`.
- It gives each published package that lacks one a Trusted Publisher, with `npm trust github`: the Consumer as repository, the release caller as workflow file (npm checks the workflow the run started from, not this repository's `release.yml`), the Environment `release` in a public repo and none otherwise, allowing `npm publish`. npm does not validate a Trusted Publisher when it is saved, so a mistake shows only as a failed publish. A new Trusted Publisher expires unless it publishes within 2 days, so run `--apply` for it when a Release is ready to merge.
- At a package npm does not have yet, it stops with exit status 1 before the report, after the steps above, and prints the commands that publish its first version from the Trunk: `npm login`, the root `build` script, then `pnpm publish` from the package's directory, with `--access public` when `.changeset/config.json` says `"access": "public"`. It adds that package nothing; running `--apply` again after the first publish adds its Trusted Publisher.

It changes only steps that are missing, so running it again changes nothing. A step it lacks the access to change stays in the report as it was, and a failed request stops it with exit status 2, naming the request. Run outside a terminal, it stops there with exit status 2 when npm wants a one-time password.

#### Run `--apply`

The token should reach neither the agent nor the shell history, and npm asks the user for its one-time password, so the user runs `npm login`, then this line, which waits for the token to be pasted, then Enter:

```sh
read -rs TOKEN && printf %s "$TOKEN" | bash <(gh api 'repos/duyquangnvx/workflows/contents/scripts/setup-consumer.sh?ref=v1' -H 'Accept: application/vnd.github.raw') --apply
```
