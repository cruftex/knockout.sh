#!/usr/bin/env bash
set -euo pipefail

build_usage() {
  cat <<'HELP'
Usage:
  scripts/build.sh             Test the clean main checkout and build it into output/, stamped
                                 with the Git-derived version (what bin/knockout.sh --version prints).
  scripts/build.sh --next      Build the next release: the release tag at HEAD, otherwise the
                                 next minor version after the highest reachable release tag.
  scripts/build.sh vX.Y.Z      Build release vX.Y.Z.

Artifacts:
  output/knockout.sh           the runner, stamped with the version
  output/knockout.sh.sha256    its checksum: (cd output && sha256sum -c knockout.sh.sha256)
  output/release.info          VERSION COMMIT

A build replaces these files in output/ and keeps other files there, such as
output/release-notes.md. Create the release draft with scripts/release.sh draft.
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

# The version bin/knockout.sh derives from Git. Runs in the repository root.
git_version() {
  local version
  version="$(bin/knockout.sh --version)" || die 'Could not read the Git version.'
  [[ $version != GIT ]] || die 'Could not derive the version from Git.'
  printf '%s\n' "$version"
}

# The release tag at HEAD, otherwise the tag of the next minor version.
next_tag() {
  local version tag
  version="$(git_version)"
  tag="v${version%%-*}"
  require_tag "$tag"
  printf '%s\n' "$tag"
}

check_release() {
  local commit="$1" current
  printf 'Testing %s\n' "$commit"
  env PATH=/usr/bin:/bin make test || die 'Release tests failed.'
  current="$(clean_main_commit)"
  [[ $current == "$commit" ]] || die 'HEAD changed during the release checks.'
}

build_package() {
  local version="$1" commit="$2" destination="$3" runner packaged
  runner="$destination/knockout.sh"
  git show "$commit:bin/knockout.sh" >"$runner" || die 'Could not read bin/knockout.sh.'
  sed -i "s/^KNOCKOUT_VERSION='GIT'$/KNOCKOUT_VERSION='$version'/" "$runner"
  chmod 755 "$runner"
  packaged="$("$runner" --version)" || die 'Could not read the packaged version.'
  [[ $packaged == "$version" ]] ||
    die "Packaged version '$packaged' does not match '$version'."

  (cd -- "$destination" && sha256sum knockout.sh >knockout.sh.sha256) ||
    die 'Could not write the checksum.'
  printf '%s %s\n' "$version" "$commit" >"$destination/release.info"
}

# Test, then build into a staging dir. Replace only the build files in output/ and keep
# other files there (e.g. release-notes.md). release.info is removed first and moved in last,
# so an interrupted build leaves no build record. Runs in the repository root.
build_release() (
  local version="$1" commit staging
  commit="$(clean_main_commit)"
  check_release "$commit"
  staging="$(mktemp -d output.tmp.XXXXXX)"
  trap 'rm -rf -- "$staging"' EXIT
  build_package "$version" "$commit" "$staging"
  mkdir -p -- output
  rm -f -- output/release.info
  mv -f -- "$staging/knockout.sh" "$staging/knockout.sh.sha256" output/
  mv -f -- "$staging/release.info" output/
  rmdir -- "$staging"
  trap - EXIT
  printf 'Built %s at %s\n%s\n' "$version" "$commit" "$PWD/output/knockout.sh"
)

build_main() (
  local version tag
  [[ $# -le 1 ]] || die 'See scripts/build.sh --help.'
  case "${1-}" in
    help|-h|--help)
      build_usage
      return 0
      ;;
    ''|--next|v*) ;;
    *) die 'See scripts/build.sh --help.' ;;
  esac
  cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null
  case "${1-}" in
    '') version="$(git_version)" ;;
    --next) tag="$(next_tag)"; version="${tag#v}" ;;
    *) require_tag "$1"; version="${1#v}" ;;
  esac
  build_release "$version"
)

# release.sh sources this file for the shared helpers; build only when executed.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  build_main "$@"
fi
