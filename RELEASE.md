# Releases

## Release assets

A release is a single file, `knockout.sh`, with the release version embedded.
Each GitHub release has two assets:

- `knockout.sh`: the runner, stamped with the release version
- `knockout.sh.sha256`: its checksum in `sha256sum` format

To check a download, put both files in one directory and run:

```bash
sha256sum -c knockout.sh.sha256
```

## Versions

Releases are tagged `vMAJOR.MINOR.PATCH`; `knockout.sh --version` of a release
prints the version without the `v`.

In a Git checkout, `--version` reports the version tag at `HEAD`, or a snapshot
such as `0.2.0-20261117.091341-5b636a8a4933fc0cbc21b3e9a4c4e8cef913693f`.
Snapshots use the next minor version after the highest reachable release tag,
starting at `0.1.0`, plus the last commit's UTC timestamp and full SHA.
Installing from Git (`scripts/install.sh`) captures that version in the
installed copy. Unstamped copies without Git metadata, including the automatic
GitHub source archives, report `GIT`.

## Making a release

Both scripts require a clean checkout of `main`. `scripts/build.sh` runs
`env PATH=/usr/bin:/bin make test` first. `scripts/release.sh draft` does not
test again: it accepts only a build of `HEAD`, which the build has tested.

```bash
scripts/build.sh              # build output/ with the Git-derived (snapshot) version
scripts/build.sh --next       # build the next release: the tag at HEAD, else the next minor
scripts/build.sh vX.Y.Z       # build a given release
scripts/release.sh draft      # create a GitHub draft release from the release build in output/
scripts/release.sh verify     # optional: recheck output/ against HEAD, the checksum and the version
```

`scripts/build.sh` writes these files to `output/`, replacing the previous
build, and prints the version and commit it built:

- `knockout.sh` and `knockout.sh.sha256`, the release assets
- `release.info`: `VERSION COMMIT`, the build record `scripts/release.sh`
  reads the tag and commit from

Other files in `output/`, such as `release-notes.md`, are kept.

A release takes these steps:

```bash
scripts/build.sh --next       # or vX.Y.Z; works offline
$release-summary              # in Codex: write output/release-notes.md (see below)
scripts/release.sh draft
```

`scripts/release.sh draft` refuses a snapshot build. It verifies `output/`,
creates and pushes the tag `v` + VERSION, creates a draft release and
uploads both assets. Rerun it to retry a failed step. It needs GitHub CLI
(`gh`) authentication and `main` to match GitHub.

The draft gets its notes from `output/release-notes.md` (an empty file is an
error). Without that file, GitHub generates them; write the file and rerun
`scripts/release.sh draft` to replace them, also on a draft that already
exists. At the end it prints the draft's notes and the next steps: check
the draft and publish it on GitHub.

### Release notes

The `release-summary` agent skill in `.agents/skills/release-summary/SKILL.md`
drafts the notes: run `$release-summary` in Codex (or ask another agent to
follow that file), before or after `scripts/build.sh`. It
compares `HEAD` with the last published GitHub release (or a base tag you
give it) and writes `output/release-notes.md` with three sections:
Incompatible Changes, Highlights and Bug Fixes. It changes no tracked file
and leaves the GitHub release alone. Review the notes before
`scripts/release.sh draft` puts them into the draft.
