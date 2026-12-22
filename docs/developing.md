# Developing

How this repo's workflows and actions are tested and linted.

## Self-tests

The `self-test*` workflows in [`.github/workflows/`](../.github/workflows/) run on every pull request against the packages under [`fixtures/`](../fixtures/) and hold what each fixture must do.

- `fixtures/good/`: must pass `check-package`.
- `fixtures/broken/`: must fail `check-package`, with the fault named in its report.
- `fixtures/release/`: goes through the actions `release` is made of, publishing to a [Verdaccio](https://verdaccio.org) service container, never to npmjs.org.

Expected failures run through the [`check-package` action](../.github/actions/check-package/action.yml), not the reusable workflow: a reusable workflow's failure fails its caller's run, while a step that uses the action can set `continue-on-error`.

**Known gap:** no self-test runs [`release.yml`](../.github/workflows/release.yml) itself. Its job conditions, permissions, Environment and `version` sub-action are checked only by the linters and a Consumer's first Release.

## The gate

`bash scripts/check.sh` runs [`actionlint`](https://github.com/rhysd/actionlint), [`shellcheck`](https://www.shellcheck.net), a ban on multi-line `run:` in composite actions, [`zizmor`](https://docs.zizmor.sh) and the [setup check](setup.md#check-the-setup)'s tests.
