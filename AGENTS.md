# Agent instructions

Reusable GitHub Actions workflows that check and release npm packages with Changesets, called by the maintainer's other repos, its Consumers. [README.md](README.md) says what they are and holds the release conventions; [docs/](docs/) holds the setup of a new Consumer, each workflow's reference and how to develop this repo.

## Project status

In use: other repos call these workflows at `@v1`. A change that breaks a caller workflow moves to `@v2`, as the [README](README.md#start) says.

## Commands

- `bash scripts/check.sh`: the local gate, needing Docker; CI's `lint` workflow runs the same script, and [docs/developing.md](docs/developing.md#the-gate) says what it checks. Its last line is `RESULT: PASS` or `RESULT: FAIL (<failed checks>)`; it must pass before work is done.
- The behaviour of the workflows and actions is tested only on GitHub, by the `self-test*` workflows on a pull request; see [docs/developing.md](docs/developing.md#self-tests).

## Coding standards

Follow [CODING_STANDARDS.md](CODING_STANDARDS.md).

## Autonomy

A: The user approves the spec and every merge.

## Agent skills

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## Verify

- `bash scripts/check.sh`: lints every workflow, action and script, locally and in CI.
- `gh pr checks <pr>`: shows the result of each self-test and lint job on a pull request.
- `gh run view <run-id> --log-failed`: reads the log of a failed job; `gh run view <run-id> --log` reads all of it.
- `gh run view <run-id> --json jobs`: lists each job's and step's outcome, such as an expected failure caught by `continue-on-error`.
