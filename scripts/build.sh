#!/usr/bin/env bash
set -euo pipefail

build_usage() {
  cat <<'HELP'
Usage:
  scripts/build.sh vX.Y.Z    Test the clean main checkout and build the release
                               artifacts into output/.

Artifacts:
  output/knockout.sh-vX.Y.Z.tar.gz   the release tarball, runner stamped with X.Y.Z
  output/release.info                TAG COMMIT SHA256 of the tarball

A new build replaces output/. Publish it with scripts/release.sh vX.Y.Z.
HELP
}

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

require_tag() {
  [[ $1 =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'Expected a release tag in the form vMAJOR.MINOR.PATCH.'
}

clean_main_commit() {
  local branch status
  branch="$(git branch --show-current)"
  [[ $branch == main ]] || die 'Check out main before releasing.'
  status="$(git status --porcelain --untracked-files=normal)"
  [[ -z $status ]] || die 'The working tree must be clean before releasing.'
  git rev-parse HEAD
}

check_release() {
  local commit="$1" current
  printf 'Testing %s\n' "$commit"
  env PATH=/usr/bin:/bin make test || die 'Release tests failed.'
  current="$(clean_main_commit)"
  [[ $current == "$commit" ]] || die 'HEAD changed during the release checks.'
}

build_package() (
  local tag="$1" commit="$2" destination="$3"
  local package="knockout.sh-$tag" staging runner version archive checksum
  staging="$(mktemp -d)"
  trap 'rm -rf -- "$staging"' EXIT

  git archive --prefix="$package/" "$commit" | tar -x -C "$staging"
  runner="$staging/$package/bin/knockout.sh"
  sed -i "s/^KNOCKOUT_VERSION='GIT'$/KNOCKOUT_VERSION='${tag#v}'/" "$runner"
  version="$("$runner" --version)" || die 'Could not read the packaged version.'
  [[ $version == "${tag#v}" ]] ||
    die "Packaged version '$version' does not match release tag '$tag'."

  archive="$destination/$package.tar.gz"
  tar -czf "$archive" -C "$staging" "$package"
  checksum="$(sha256sum <"$archive")"
  printf '%s %s %s\n' "$tag" "$commit" "${checksum%% *}" >"$destination/release.info"
)

# Test, then build into a staging dir that replaces output/ only when complete.
# Runs in the repository root.
build_release() (
  local tag="$1" commit staging
  require_tag "$tag"
  commit="$(clean_main_commit)"
  check_release "$commit"
  staging="$(mktemp -d output.tmp.XXXXXX)"
  trap 'rm -rf -- "$staging"' EXIT
  build_package "$tag" "$commit" "$staging"
  rm -rf -- output
  mv -T -- "$staging" output
  trap - EXIT
  printf '%s\n' "$PWD/output/knockout.sh-$tag.tar.gz"
)

build_main() (
  case "${1:-help}" in
    help|-h|--help)
      [[ $# -le 1 ]] || die 'See scripts/build.sh --help.'
      build_usage
      return 0
      ;;
    v*) [[ $# == 1 ]] || die 'See scripts/build.sh --help.' ;;
    *) die 'See scripts/build.sh --help.' ;;
  esac
  cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null
  build_release "$1"
)

# release.sh sources this file for the shared helpers; build only when executed.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  build_main "$@"
fi
