#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'HELP'
Usage:
  scripts/release.sh vX.Y.Z    Publish output/ as a GitHub draft: verify the build, retest,
                                 push the tag, and attach knockout.sh and knockout.sh.sha256.
                                 Runs scripts/build.sh vX.Y.Z first if output/ has no build
                                 for the tag.
  scripts/release.sh --next    The same for the next release tag (see scripts/build.sh --next).
  scripts/release.sh verify    Check the commit, checksum, and version of output/.

To inspect a release before pushing the tag:
  scripts/build.sh --next
  scripts/release.sh verify
  output/knockout.sh --version
  scripts/release.sh --next

The first three steps work offline. Rerun the last step to retry.
Publishing requires GitHub CLI authentication and main to match GitHub.
Use $release-summary in Codex for release notes, then publish the draft in GitHub.
HELP
}

# die, require_tag, clean_main_commit, next_tag and check_release.
source "$(dirname -- "${BASH_SOURCE[0]}")/build.sh"

# Read the build record without executing it. Return values to main.
read_build_record() {
  local directory="$1" extra
  IFS=' ' read -r release_version release_commit extra <"$directory/release.info" ||
    die "Could not read build record in $directory."
  [[ $release_version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9]{8}\.[0-9]{6}-[0-9a-f]+)?$ &&
     $release_commit =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && -z $extra ]] ||
    die "Invalid build record in $directory."
  [[ -f $directory/knockout.sh ]] || die "Missing release file: $directory/knockout.sh"
  [[ -f $directory/knockout.sh.sha256 ]] || die "Missing checksum file: $directory/knockout.sh.sha256"
}

# Check a build dir with knockout.sh and knockout.sh.sha256 against VERSION and COMMIT.
verify_package() {
  local version="$1" commit="$2" directory="$3" head line
  head="$(git rev-parse HEAD)"
  [[ $head == "$commit" ]] ||
    die "Built commit $commit differs from HEAD $head. Run scripts/build.sh again."
  IFS= read -r line <"$directory/knockout.sh.sha256" && [[ $line =~ ^[0-9a-f]{64}\ \ knockout\.sh$ ]] ||
    die "Invalid checksum file: $directory/knockout.sh.sha256"
  (cd -- "$directory" && sha256sum --quiet --strict -c knockout.sh.sha256) >/dev/null 2>&1 ||
    die "Release file checksum changed: $directory/knockout.sh"
  grep -Fqx "KNOCKOUT_VERSION='$version'" "$directory/knockout.sh" ||
    die "Release file is not the runner stamped for $version."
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

# Prints DRAFT, whether all release assets are uploaded, and the URL.
existing_github_release() {
  local tag="$1"
  gh api --hostname github.com --paginate \
    'repos/cruftex/knockout.sh/releases?per_page=100' \
    --jq ".[] | select(.tag_name == \"$tag\") |
      [.draft,
        ([\"knockout.sh\", \"knockout.sh.sha256\"] - [.assets[] | select(.state == \"uploaded\") | .name]
          | length == 0),
        .html_url] | @tsv"
}

draft_release() (
  local tag="$1" commit="$2" directory="$3"
  local repo='github.com/cruftex/knockout.sh' tag_ref="refs/tags/$1"
  local current remote_tag local_tag= fetch_url push_url staging
  local existing is_draft has_assets draft_url=

  current="$(clean_main_commit)"
  [[ $current == "$commit" ]] || die "HEAD differs from the built commit. Run scripts/build.sh $tag again."
  staging="$(mktemp -d)"
  trap 'rm -rf -- "$staging"' EXIT
  cp -- "$directory/knockout.sh" "$directory/knockout.sh.sha256" "$staging/"
  verify_package "${tag#v}" "$commit" "$staging"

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

  existing="$(existing_github_release "$tag")"
  if [[ -n $existing ]]; then
    IFS=$'\t' read -r is_draft has_assets draft_url <<< "$existing"
    if [[ $is_draft != true || $has_assets == true ]]; then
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
  # --clobber replaces assets left over from a failed upload.
  gh release upload "$tag" --repo "$repo" --clobber \
    "$staging/knockout.sh" "$staging/knockout.sh.sha256" ||
    die "Asset upload failed for $draft_url. Rerun the same command to retry."
  printf 'Review and publish the draft on GitHub\n%s\n' "$draft_url"
)

main() (
  local command="${1:-help}" tag built_version= extra
  local release_version release_commit
  case "$command" in
    help|-h|--help)
      [[ $# -le 1 ]] || die 'See scripts/release.sh --help.'
      usage
      return 0
      ;;
    verify|--next|v*)
      [[ $# == 1 ]] || die 'See scripts/release.sh --help.'
      ;;
    *) die 'See scripts/release.sh --help.' ;;
  esac

  cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null
  if [[ $command == verify ]]; then
    [[ -d output ]] || die 'Nothing built in output/. Run scripts/build.sh first.'
    read_build_record output
    verify_package "$release_version" "$release_commit" output
    printf 'Verified %s at %s\n%s\n' "$release_version" "$release_commit" "$PWD/output/knockout.sh"
    return 0
  fi

  if [[ $command == --next ]]; then
    tag="$(next_tag)"
  else
    tag="$command"
    require_tag "$tag"
  fi
  if [[ -f output/release.info ]]; then
    IFS=' ' read -r built_version extra <output/release.info || built_version=
  fi
  if [[ $built_version != "${tag#v}" ]]; then
    scripts/build.sh "$tag"
  fi
  read_build_record output
  [[ $release_version == "${tag#v}" ]] || die "output/ holds $release_version, not $tag."
  draft_release "$tag" "$release_commit" output
)

main "$@"
