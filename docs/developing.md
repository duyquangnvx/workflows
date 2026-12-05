# Developing

How this repo's workflows and actions are tested and linted.

## Self-tests

The [`self-test`](../.github/workflows/self-test.yml) workflow runs on every pull request against the packages under [`fixtures/`](../fixtures/):

- `fixtures/good/` must pass `check-package`, called through the reusable workflow as a Consumer's caller workflow calls it.
- `fixtures/good/agent-cli`, an Agent CLI built on agentcli that depends on an unpublished sibling library with no `bin`, and `fixtures/broken/cli-fails`, a CLI whose bin imports a file `files` leaves out, run with `cli` on; `cli-fails` also runs with it off, where it passes.
- Every fixture also runs through the [setup](../.github/actions/setup/action.yml) and [check-package](../.github/actions/check-package/action.yml) actions the workflow is made of, with the expected outcome and the report lines it must contain. A fixture in `fixtures/broken/` must fail with its fault named. A reusable workflow's failure fails its caller's run, so the expected failures run through the action, where `continue-on-error` can catch them.
- `fixtures/release/pair` goes through `release`'s sub-actions against a [Verdaccio](https://verdaccio.org) registry in a service container, never npmjs.org, as a repository of its own whose origin is a throwaway local one. It must publish the bumped package and the unpublished one at their versions, tag both, and then find nothing left to release. With a tag lost from origin, `push-tags` must fail while origin rejects tag pushes and then push it back. A forced rerun of `pack` and `publish`, planning again, must succeed and publish nothing. The publish action pushes tags through the GitHub API, which would tag this repository, so the self-test leaves that to `push-tags`.
- `fixtures/release/branches` has a build, an install script and a `prepublishOnly` that fails. It goes the same way through a Maintenance release, in [`self-test-line`](../.github/workflows/self-test-line.yml), which builds, uploads the built tree, installs again from a clean tree with scripts off, downloads it, and must publish the built file onto `release-1`, leaving `latest` on 2.0.0. It also goes through a Prerelease, in [`self-test-prerelease`](../.github/workflows/self-test-prerelease.yml), which must land on `beta` and leave `latest` on 1.0.0, and then leaves pre mode, merges into the Trunk and must publish the stable version onto `latest`, leaving `beta` alone. That one also checks the pre mode rules on each kind of branch. Each is a workflow of its own because `select-mode` uploads its plan under a name only one job per run can use.

The self-test runs the actions and sub-actions, not `release.yml` itself: its job conditions, permissions, Environment and the `version` sub-action are checked only by `actionlint` and a Consumer's first Release.

## The gate

`bash scripts/check.sh`, which needs Docker, runs [`actionlint`](https://github.com/rhysd/actionlint) on the workflows, [`shellcheck`](https://www.shellcheck.net) on every `.sh`, and [`zizmor`](https://docs.zizmor.sh) on the workflows and actions, and fails when a composite action has a multi-line `run:`, which neither linter reads: its script belongs in a `.sh` beside `action.yml`. It also runs [`scripts/setup-consumer.test.sh`](../scripts/setup-consumer.test.sh), which tests the [setup check](setup.md#check-the-setup) through its command line, with `gh`, `npm`, `pnpm` and `curl` replaced by stubs that answer canned output, so it needs `git` and `node` but no network. The [`lint`](../.github/workflows/lint.yml) workflow runs it on every pull request; run it locally before pushing.
