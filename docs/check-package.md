# `check-package`

The [`check-package`](../.github/workflows/check-package.yml) workflow checks on a pull request that each Publishable package packs into a tarball that installs and resolves. A Consumer calls it from the caller workflow in [setup](setup.md#2-check-packages-on-pull-requests).

## Inputs

| Input | Default | Meaning |
| --- | --- | --- |
| `working-directory` | `.` | Directory of the pnpm project, relative to the repository root |
| `cli` | `false` | Turns on the CLI check, step 7 below; the [action's `cli` input](../.github/actions/check-package/action.yml) defines it |

## Steps

On Node 24, it:

1. Installs with `pnpm install --frozen-lockfile`, using the pnpm version the project's `packageManager` names.
2. Runs the project's root `build` script, if it has one. A monorepo's root `build` builds every package, as `pnpm -r build` does.
3. Packs each Publishable package with `pnpm pack`.
4. Checks that each tarball's `package.json` has `repository` as an object with a non-empty `url`; a string, such as `github:owner/repo`, which pnpm 10 packs as it is, fails. npm rejects a publish with provenance, as `release` makes on a public repo, whose `repository.url` does not name the repository it runs in, so set `"repository": { "type": "git", "url": "https://github.com/<owner>/<repo>" }`, with `directory` for a package in a monorepo.
5. Runs `publint --strict` on each tarball.
6. Runs `attw` on each tarball that holds type declarations: with profile `esm-only` for a package whose `type` is `module` and whose `exports` have no `require` condition, and `node16` otherwise. `node10` resolution is never checked.
7. With `cli`, installs every tarball together with npm, so a CLI's dependency on a sibling package resolves to that sibling's tarball, and runs [agentcli's `checkInstall`](https://github.com/duyquangnvx/agentcli/blob/main/packages/agentcli/docs/reference/testkit.md#checkinstall) on each package that has a `bin`, as an Agent CLI must pass. A file the bin needs but `files` leaves out fails here, though it runs from source. npm reads the project's `.npmrc`, so a dependency from another registry installs.

It fails when no package is publishable, and when packing or any check fails on any package. The job summary names each package and each check's result, with the tool's message for a failure.
