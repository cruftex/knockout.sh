#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'HELP'
Usage:
  scripts/release.sh vX.Y.Z    Publish output/ as a GitHub draft: verify the build, retest,
                                 push the tag, and attach the tarball. Runs scripts/build.sh vX.Y.Z
                                 first if output/ has no build for the tag.
  scripts/release.sh verify    Check the commit, checksum, and version of output/.

To inspect a release before pushing the tag:
  scripts/build.sh v0.1.0
  scripts/release.sh verify
  tar -tzf output/knockout.sh-v0.1.0.tar.gz
  scripts/release.sh v0.1.0

The first three steps work offline. Rerun the last step to retry.
Publishing requires GitHub CLI authentication and main to match GitHub.
Use $release-summary in Codex for release notes, then publish the draft in GitHub.
HELP
}

# die, require_tag, clean_main_commit and check_release.
source "$(dirname -- "${BASH_SOURCE[0]}")/build.sh"

# Read the build record without executing it. Return values to main.
read_build_record() {
  local directory="$1" extra expected_checksum
  IFS=' ' read -r release_tag release_commit expected_checksum extra <"$directory/release.info" ||
    die "Could not read build record in $directory."
  require_tag "$release_tag"
  [[ $release_commit =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ &&
     $expected_checksum =~ ^[0-9a-f]{64}$ && -z $extra ]] ||
    die "Invalid build record in $directory."

  release_archive="$directory/knockout.sh-$release_tag.tar.gz"
  [[ -f $release_archive ]] || die "Missing archive: $release_archive"
  release_checksum="$expected_checksum"
}

verify_package() {
  local tag="$1" commit="$2" archive="$3" expected_checksum="$4"
  local current_checksum head runner_path
  head="$(git rev-parse HEAD)"
  [[ $head == "$commit" ]] ||
    die "Built commit $commit differs from HEAD $head. Run scripts/build.sh $tag again."
  current_checksum="$(sha256sum <"$archive")"
  [[ ${current_checksum%% *} == "$expected_checksum" ]] ||
    die "Archive checksum changed: $archive"

  runner_path="knockout.sh-$tag/bin/knockout.sh"
  if ! tar -xOzf "$archive" "$runner_path" | grep -Fx "KNOCKOUT_VERSION='${tag#v}'" >/dev/null; then
    die "Archive does not contain the runner stamped for $tag."
  fi
}

require_release_remote() {
  case "$1" in
    git@github.com:cruftex/knockout.sh|git@github.com:cruftex/knockout.sh.git|\
    ssh://git@github.com/cruftex/knockout.sh|ssh://git@github.com/cruftex/knockout.sh.git|\
    https://github.com/cruftex/knockout.sh|https://github.com/cruftex/knockout.sh.git)
      ;;
    *) die 'Origin must fetch from and push to github.com/cruftex/knockout.sh.' ;;
  esac
}

remote_tag_for_release() {
  local tag_ref="$1" commit="$2"
  local refs object ref main= tag= peeled_tag=
  refs="$(git ls-remote origin refs/heads/main "$tag_ref" "${tag_ref}^{}")"
  while IFS=$'\t' read -r object ref; do
    case "$ref" in
      refs/heads/main) main="$object" ;;
      "$tag_ref") tag="$object" ;;
      "${tag_ref}^{}") peeled_tag="$object" ;;
    esac
  done <<< "$refs"

  [[ $main == "$commit" ]] || die 'Local main must match main on GitHub.'
  [[ -z $tag || ${peeled_tag:-$tag} == "$commit" ]] ||
    die "GitHub tag ${tag_ref#refs/tags/} points to a different object."
  printf '%s\n' "$tag"
}

existing_github_release() {
  local tag="$1" asset="$2"
  gh api --hostname github.com --paginate \
    'repos/cruftex/knockout.sh/releases?per_page=100' \
    --jq ".[] | select(.tag_name == \"$tag\") |
      [.draft, any(.assets[]; .name == \"$asset\" and .state == \"uploaded\"),
        ([.assets[] | select(.name == \"$asset\" and .state == \"starter\") | .id] | first // 0),
        .html_url] | @tsv"
}

draft_release() (
  local tag="$1" commit="$2" archive="$3" checksum="$4"
  local repo='github.com/cruftex/knockout.sh' tag_ref="refs/tags/$1"
  local current remote_tag local_tag= fetch_url push_url staging upload_archive
  local existing is_draft has_asset starter_asset=0 draft_url=

  current="$(clean_main_commit)"
  [[ $current == "$commit" ]] || die "HEAD differs from the built commit. Run scripts/build.sh $tag again."
  staging="$(mktemp -d)"
  trap 'rm -rf -- "$staging"' EXIT
  upload_archive="$staging/${archive##*/}"
  cp -- "$archive" "$upload_archive"
  verify_package "$tag" "$commit" "$upload_archive" "$checksum"

  command -v gh >/dev/null || die 'Install the GitHub CLI (gh) before releasing.'
  fetch_url="$(git remote get-url origin)"
  push_url="$(git remote get-url --push --all origin)"
  require_release_remote "$fetch_url"
  require_release_remote "$push_url"
  remote_tag="$(remote_tag_for_release "$tag_ref" "$commit")"
  if git show-ref --verify --quiet "$tag_ref"; then
    local_tag="$(git rev-parse "${tag_ref}^{}")"
    [[ $local_tag == "$commit" ]] || die "Local tag $tag points to a different object."
  fi
  gh auth status --hostname github.com ||
    die 'Authenticate GitHub CLI for github.com before releasing.'

  existing="$(existing_github_release "$tag" "${archive##*/}")"
  if [[ -n $existing ]]; then
    IFS=$'\t' read -r is_draft has_asset starter_asset draft_url <<< "$existing"
    if [[ $is_draft != true || $has_asset == true ]]; then
      printf 'GitHub already has a release or draft for %s\n%s\n' "$tag" "$draft_url"
      return 0
    fi
  fi

  check_release "$commit"
  remote_tag="$(remote_tag_for_release "$tag_ref" "$commit")"
  if [[ -z $remote_tag ]]; then
    if [[ -z $local_tag ]]; then
      git tag --annotate "$tag" --message "knockout.sh $tag" "$commit"
    fi
    printf 'Pushing tag %s to GitHub\n' "$tag"
    git push origin "$tag_ref:$tag_ref"
  fi

  if [[ -z $draft_url ]]; then
    draft_url="$(gh release create "$tag" --repo "$repo" --verify-tag --draft \
      --title "knockout.sh $tag" --generate-notes)" ||
      die 'Draft creation failed. Rerun the same command to reuse the pushed tag.'
  fi
  if [[ $starter_asset != 0 ]]; then
    gh api --hostname github.com --method DELETE "repos/cruftex/knockout.sh/releases/assets/$starter_asset"
  fi
  gh release upload "$tag" --repo "$repo" "$upload_archive" ||
    die "Asset upload failed for $draft_url. Rerun the same command to retry."
  printf 'Review and publish the draft on GitHub\n%s\n' "$draft_url"
)

main() (
  local command="${1:-help}" built_tag= extra
  local release_tag release_commit release_archive release_checksum
  case "$command" in
    help|-h|--help)
      [[ $# -le 1 ]] || die 'See scripts/release.sh --help.'
      usage
      return 0
      ;;
    verify|v*)
      [[ $# == 1 ]] || die 'See scripts/release.sh --help.'
      ;;
    *) die 'See scripts/release.sh --help.' ;;
  esac

  cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null
  if [[ $command == verify ]]; then
    [[ -d output ]] || die 'Nothing built in output/. Run scripts/build.sh vX.Y.Z first.'
    read_build_record output
    verify_package "$release_tag" "$release_commit" "$release_archive" "$release_checksum"
    printf 'Verified %s at %s\n%s\n' "$release_tag" "$release_commit" "$release_archive"
    return 0
  fi

  require_tag "$command"
  if [[ -f output/release.info ]]; then
    IFS=' ' read -r built_tag extra <output/release.info || built_tag=
  fi
  if [[ $built_tag != "$command" ]]; then
    scripts/build.sh "$command"
  fi
  read_build_record output
  draft_release "$release_tag" "$release_commit" "$release_archive" "$release_checksum"
)

main "$@"
