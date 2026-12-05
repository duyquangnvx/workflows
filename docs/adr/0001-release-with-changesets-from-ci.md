# Release with Changesets from CI, with the Version PR as the gate

Status: accepted. Supersedes ADR 0001 of `@duyquangnvx/release`, "Keep our release model; pnpm does the mechanics".

Every repo releases with Changesets, from CI, through the workflows in this repo. Each change is a Changeset, every package versions on its own, and CI keeps a Version PR open that applies the pending ones; merging it approves the Release, and CI then publishes what the registry lacks. npmjs.org publishes through npm Trusted Publishing, with no token and with provenance on public repos.

The custom tool, `@duyquangnvx/release`, no longer fit:

- It gives a monorepo one `vX.Y.Z` tag for all its packages, so an unrelated change bumps every package. Changesets versions each package on its own and tags it `<pkg>@X.Y.Z`.
- It refuses a prerelease, so a beta could not ship. Changesets' pre mode ships one.
- npmjs.org published only from the maintainer's terminal with 2FA, which tied up their machine. Trusted Publishing from CI leaves no long-lived npm token to leak and gives public packages provenance.
- The reasons its ADR 0001 kept a custom model are gone: the skill's version stamp and the Skill Hub were dropped (duyquangnvx/issues#462), and the `--version` check moved to agentcli's `checkInstall` (duyquangnvx/issues#464). That ADR named publishing from CI as the trigger to revisit Changesets.

Of ten major JS projects surveyed (vercel/ai, next.js, turborepo, vite, TanStack, pnpm, astro, tRPC, zod, ky), nine publish from GitHub Actions with Trusted Publishing, and Changesets is the common choice for independently versioned monorepos.

The Version PR merge is the approval gate in every repo because GitHub Free gives a private repo no Environments or required reviewers. A public repo adds a GitHub Environment with a required reviewer as a second gate.

## Considered Options

- **Add CI publishing to `@duyquangnvx/release`** (duyquangnvx/issues#406). Rejected: it would build, inside a custom tool, what `changesets/action` and Trusted Publishing already do.
- **npm staged publishing**, where CI queues a version and the maintainer approves it with 2FA. Not now: the Version PR and the Environment are the gate. Revisit if a stronger supply-chain gate is wanted.

## Consequences

- Packaging mistakes must surface on the PR, since nobody packs by hand before a Release any more: `check-package` packs each Publishable package and runs `publint` and `attw`.
- Each repo's Trusted Publisher on npmjs.com names the caller's workflow file, not the shared one, and npm does not check it when it is saved, so a wrong name shows only at the first publish.
- `@zp/*` packages on GitLab ZPS's own registry cannot use Trusted Publishing, which does not support self-managed GitLab. They follow the same conventions through a GitLab CI/CD component that publishes with `CI_JOB_TOKEN`.
- When CI is down, a maintainer releases locally with `changeset version`, a commit, then `changeset publish` (with `--otp` for npmjs.org).
