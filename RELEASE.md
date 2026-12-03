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

Both scripts require a clean checkout of `main` and run
`env PATH=/usr/bin:/bin make test` first.

```bash
scripts/build.sh              # build output/ with the Git-derived (snapshot) version
scripts/build.sh --next       # build the next release: the tag at HEAD, else the next minor
scripts/build.sh vX.Y.Z       # build a given release
scripts/release.sh verify     # check output/ against HEAD, the checksum and the version
scripts/release.sh --next     # publish as a GitHub draft (or vX.Y.Z)
```

`scripts/build.sh` writes to `output/`, replacing the previous build:

- `knockout.sh` and `knockout.sh.sha256`, the release assets
- `release.info`: `VERSION COMMIT`

To inspect a release before pushing the tag:

```bash
scripts/build.sh --next
scripts/release.sh verify
output/knockout.sh --version
scripts/release.sh --next
```

The first three steps work offline. `scripts/release.sh` builds first if
`output/` holds no build for the tag, retests, creates and pushes the tag,
creates a draft release and uploads both assets. Rerun it to retry a failed
step. Publishing requires GitHub CLI (`gh`) authentication and `main` to match
GitHub. Review and publish the draft on GitHub.
