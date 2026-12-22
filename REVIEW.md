# Review instructions

Failure in this repo means a Consumer publishes the wrong version or onto the wrong dist-tag, or a Consumer's caller workflow pinned at `@v1` breaks. A finding that can cause it is always Important.

- A claim about behavior needs a file and a line as evidence.
- When a bug is one case of a pattern, say so and list the other cases, so every one gets fixed.
- Skip lockfiles and anything [`scripts/check.sh`](scripts/check.sh) already checks.
- Style and naming are Nits: report at most five, and they never block a merge.

## When this part changes

- **`release-branch`, or how `release.yml` publishes**: trace the Trunk, `release/<line>` and `next` through it. A Line publishes onto `release-<line>` with no GitHub Release, `next` publishes onto `beta` and only in pre mode, and neither moves a published package's `latest`.
- **A job in `release.yml`**: no self-test runs its conditions, permissions or environment variables, so read them.
  - Only `pack`, which holds no write permission, runs the project's lifecycle scripts; every other job sets `pnpm_config_ignore_scripts`.
  - Its git commands work in a private Consumer, where a checkout without credentials cannot fetch.
- **`push-tags` or `repair-tags`**: a tag that did not reach origin fails the run, and **Re-run all jobs** then pushes it.
- **An input, secret, permission or check of `release` or `check-package`**: a caller workflow written for the current `@v1` still passes unedited. A job that needs a permission the [documented caller](docs/setup.md#5-release-on-push) does not grant breaks every Consumer.
- **`check-package`**: a package it cannot list, pack or read fails by name; it is never skipped.
- **`setup-consumer.sh`**: what it cannot read is `unknown`, never `ok`, and `--apply` writes only what is `missing`.
