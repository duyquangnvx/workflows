# Releasing

How a repo turns its changes into versions of its npm packages that the registry serves, the same way in every repo that uses these workflows.

## Language

**Release**:
A version of one package that its registry serves, with that version's tag on origin.
_Avoid_: publish (only one step of it), deploy

**Changeset**:
A record of one change that names which packages it bumps, by how much, and the changelog text for it; an empty one names none, recording that the change releases nothing.
_Avoid_: changelog entry, intent file

**Version PR**:
The pull request (a merge request on GitLab) that applies the pending Changesets, showing the version bumps and changelogs they make; merging it approves those Releases.
_Avoid_: release PR, release commit

**Trunk**:
The branch the newest Line releases from: `main`, unless the repo names another.
_Avoid_: main branch, default branch, release branch

**Line**:
The versions that may follow each other without a breaking change: those sharing `major.minor` below 1.0, and `major` from 1.0 on.
_Avoid_: branch, track, series

**Maintenance release**:
A Release on a Line older than the one the registry's `latest` is on, which never moves `latest`.
_Avoid_: patch release, backport, older line

**Prerelease**:
A Release whose version has a prerelease part, such as `2.0.0-beta.1`, for early adopters to try before it is `latest`, which never moves `latest`.
_Avoid_: beta (the dist-tag it lands on), canary, preview

**Consumer**:
A repo that releases its packages through these workflows, by calling them from its own workflow files.
_Avoid_: caller repo, downstream repo

**Publishable package**:
A package in a repo's workspace that is not marked `private`, and so is checked and released.
_Avoid_: public package (that is about access, not publishing)

**Agent CLI**:
A Publishable package whose bin is a command-line tool built for agents to call, which reports its own version as JSON on `--version`.
_Avoid_: CLI package, tool
