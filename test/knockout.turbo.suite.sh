#!/usr/bin/env bash
# knockout.sh self-test suite. t_unit_* source the knockout.sh under test and
# call its functions; t_int_* run the complete script. Runs via knockout.sh, a
# second time independently via test/knockout-test.sh, or one case:
#   test/knockout.turbo.suite.sh <name>
# Tests another implementation with the normal knockout.sh as harness:
#   KO_UNDER_TEST=/path/to/other/knockout.sh knockout.sh run test
set -euo pipefail
source <(knockout.sh fn-suite)

# Implementation under test: the knockout running this suite (first on PATH via
# knockout's private link dir), or another one via KO_UNDER_TEST. Resolved to an
# absolute path because tests cd and run with a reduced PATH.
ko_wanted="${KO_UNDER_TEST:-knockout.sh}"
if ! KO_UNDER_TEST="$(type -P "$ko_wanted")"; then
  printf 'knockout under test not found: %s\n' "$ko_wanted" >&2
  exit 2
fi
KO_UNDER_TEST="$(readlink -f "$KO_UNDER_TEST")"

# Unit tests call knockout's functions directly.
# shellcheck source=../bin/knockout.sh
source "$KO_UNDER_TEST"

KO_RC=0

fail_msg() {
  printf '    %s\n' "$*" >&2
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local label="${3:-values differ}"

  if [[ "$expected" != "$actual" ]]; then
    fail_msg "$label"
    fail_msg "expected: $expected"
    fail_msg "actual:   $actual"
    return 1
  fi
}

assert_file_empty() {
  local path="$1"
  if [[ -s "$path" ]]; then
    fail_msg "expected empty file: $path"
    sed 's/^/      | /' "$path" >&2
    return 1
  fi
}

assert_contains() {
  local path="$1"
  local needle="$2"

  if ! grep -Fq -- "$needle" "$path"; then
    fail_msg "expected $path to contain: $needle"
    sed 's/^/      | /' "$path" >&2
    return 1
  fi
}

assert_not_contains() {
  local path="$1"
  local needle="$2"

  if grep -Fq -- "$needle" "$path"; then
    fail_msg "expected $path not to contain: $needle"
    sed 's/^/      | /' "$path" >&2
    return 1
  fi
}

assert_line_count_regex() {
  local path="$1"
  local regex="$2"
  local expected="$3"
  local count

  count="$(grep -Ec -- "$regex" "$path" || true)"
  assert_eq "$expected" "$count" "unexpected matching line count for $regex"
}

run_ko() {
  local out_file="$1"
  local err_file="$2"
  shift 2

  : >"$out_file"
  : >"$err_file"

  set +e
  "$KO_UNDER_TEST" "$@" >"$out_file" 2>"$err_file"
  KO_RC=$?
  set -e
}

# Like run_ko, but in-process: init_run + run_paths of the sourced knockout in a
# subshell (state isolation; die exits only the subshell). Mirrors main: strict
# mode, the knockout.sh link dir first on PATH, exit 1 on test errors. One progress line per test,
# or compact progress with KO_COMPACT=1; KO_VERBOSE sets the -v level.
run_unit() {
  local out_file="$1"
  local err_file="$2"
  shift 2
  local kt
  kt="$(mktemp -d "$CASE_ROOT/run.XXXXXX")"

  set +e
  (
    set -euo pipefail
    VERBOSE=${KO_VERBOSE:-$(( ${KO_COMPACT:-0} ? 0 : 1 ))}
    init_run "$kt"
    put_self_on_path "$KO_UNDER_TEST"
    run_paths "$@"
    [[ "$had_test_error" -eq 0 ]]
  ) >"$out_file" 2>"$err_file" </dev/null
  KO_RC=$?
  set -e
}

make_executable() {
  chmod +x "$1"
}

# Per-case temp root, removed when the case ends (every case runs in its own
# subshell or process). Call as: case_dir NAME; d="$CASE_DIR"
CASE_ROOT=""
CASE_DIR=""
case_dir() {
  if [[ -z "$CASE_ROOT" ]]; then
    CASE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ko-test.XXXXXXXXXX")"
    trap 'rm -rf "$CASE_ROOT"' EXIT
  fi
  CASE_DIR="$CASE_ROOT/$1"
  mkdir -p "$CASE_DIR"
}

t_int_usage_without_args() {
  echo "# a bare call without a test dir in the cwd fails with one line, no usage, no recursion"
  local d out err
  case_dir usage; d="$CASE_DIR"
  out="$d/out"
  err="$d/err"

  # Only a nested test dir: a bare call must not recurse (and never find this repo's tests).
  mkdir -p "$d/sub/knockout-tests"
  printf 'echo nested >&2; exit 1\n' >"$d/sub/knockout-tests/n.sh"
  local here="$PWD"
  cd "$d"
  run_ko "$out" "$err"
  cd "$here"
  assert_eq "2" "$KO_RC" "no test dir should exit 2" || return
  assert_file_empty "$out" || return
  assert_eq 'knockout.sh: Run failed, no test directory here (Either in knockout-tests/ or .knockout-tests marker). Stop.' "$(<"$err")" "one make-style line, no usage" || return
}

t_int_failing_examples() {
  echo "# examples/failing (skipped by discover) fails exactly as documented"
  local d ex
  case_dir failing-examples; d="$CASE_DIR"
  ex="$(cd "$(dirname "${BASH_SOURCE[0]}")/../examples/failing" && pwd)"
  [[ ! -e "$ex/.knockout-tests" ]] || { fail_msg "examples/failing must have no marker"; return 1; }

  run_ko "$d/out" "$d/err" run "$ex"
  assert_eq "1" "$KO_RC" "the failing examples should fail" || return
  assert_contains "$d/out" "8 tests: 5 passed, 2 failed, 1 skipped, 0 not run, 0 suite errors" || return
  assert_contains "$d/err" "test: $ex/greeting-test.sh" || return
  assert_contains "$d/err" "expected hello, got: hallo" || return
  assert_contains "$d/err" "test: $ex/data-driven.suite.sh::sum::sum_loop::7::-9::-2" || return
  assert_line_count_regex "$d/err" '^Hint: you can rerun a single test with: knockout.sh run ' 1 || return
}

t_int_rerun_hint_names_invoked_command() {
  echo "# the rerun hint names knockout.sh by name if PATH finds this copy, else by its invoked path"
  local d ko_word rc=0
  case_dir hint-command; d="$CASE_DIR"
  printf 'echo nope >&2; exit 1\n' >"$d/fail.sh"
  shell_word "$KO_UNDER_TEST" ko_word

  env PATH=/usr/bin:/bin "$KO_UNDER_TEST" run "$d/fail.sh" >"$d/path.out" 2>"$d/path.err" || rc=$?
  assert_eq "1" "$rc" || return
  assert_contains "$d/path.err" "Hint: you can rerun a single test with: $ko_word run $d/fail.sh" || return

  rc=0
  env PATH="$(dirname "$KO_UNDER_TEST"):/usr/bin:/bin" knockout.sh run "$d/fail.sh" >"$d/name.out" 2>"$d/name.err" || rc=$?
  assert_eq "1" "$rc" || return
  assert_contains "$d/name.err" "Hint: you can rerun a single test with: knockout.sh run $d/fail.sh" || return
}

t_int_version() {
  echo "# --version and -V print the embedded value outside Git and resolves snapshots in a checkout"
  local d out err checkout sha version installed
  case_dir version; d="$CASE_DIR"
  out="$d/out"
  err="$d/err"
  checkout="$d/checkout"
  local installer
  installer="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/scripts/install.sh"
  sed "s/^KNOCKOUT_VERSION='[^']*'$/KNOCKOUT_VERSION='GIT'/" "$KO_UNDER_TEST" >"$d/knockout.sh"
  make_executable "$d/knockout.sh"
  local KO_UNDER_TEST="$d/knockout.sh"
  cd "$d"

  run_ko "$out" "$err" --version
  assert_eq "0" "$KO_RC" "--version should exit before discovery" || return
  assert_file_empty "$err" || return
  cmp -s "$out" <(printf 'GIT\n') ||
    { fail_msg "expected exactly one line with the embedded GIT value"; return 1; }

  run_ko "$out" "$err" -V
  assert_eq "0" "$KO_RC" "-V should exit before discovery" || return
  assert_file_empty "$err" || return
  cmp -s "$out" <(printf 'GIT\n') ||
    { fail_msg "-V: expected exactly one line with the embedded GIT value"; return 1; }

  run_ko "$out" "$err" run --version
  assert_eq "2" "$KO_RC" "run --version should be rejected" || return
  assert_file_empty "$out" || return
  assert_eq 'knockout.sh: --version must be used alone (see knockout.sh --help)' "$(<"$err")" "one-line usage error" || return

  run_ko "$out" "$err" -V -k
  assert_eq "2" "$KO_RC" "-V with other options should be rejected" || return
  assert_file_empty "$out" || return
  assert_contains "$err" "-V must be used alone" || return

  mkdir -p "$checkout/bin" "$checkout/scripts"
  cp -- "$KO_UNDER_TEST" "$checkout/bin/knockout.sh"
  cp -- "$installer" "$checkout/scripts/install.sh"
  local KO_UNDER_TEST="$checkout/bin/knockout.sh"
  git init -q "$checkout" || return
  git -C "$checkout" add bin/knockout.sh || return
  GIT_COMMITTER_DATE='2024-02-03T04:05:06+05:30' git -C "$checkout" \
    -c user.name=Test -c user.email=test@example.org -c commit.gpgSign=false commit -qm first || return
  sha="$(git -C "$checkout" rev-parse HEAD)" || return
  version="0.1.0-20240202.223506-$sha"
  assert_eq "$version" "$("$KO_UNDER_TEST" --version)" "untagged snapshot" || return
  (
    unset KNOCKOUT_VERSION
    git() { fail_msg "Git called while sourcing"; return 1; }
    source "$KO_UNDER_TEST"
    unset -f git
    assert_eq GIT "$KNOCKOUT_VERSION" "sourced version" || return
    assert_eq GIT "$(bash -c 'printf "%s" "${KNOCKOUT_VERSION-}"')" "exported checkout version" || return
    assert_eq "$version" "$(knockout_version)" "on-demand version"
  ) || return

  PREFIX="$d/install" "$checkout/scripts/install.sh" >"$out" || return
  installed="$d/install/bin/knockout.sh"
  git -C "$checkout" -c user.name=Test -c user.email=test@example.org \
    -c tag.gpgSign=false tag -am release v0.1.0 || return
  assert_eq 0.1.0 "$("$KO_UNDER_TEST" --version)" "exact release tag" || return
  GIT_COMMITTER_DATE='2024-02-04T01:02:03Z' git -C "$checkout" \
    -c user.name=Test -c user.email=test@example.org -c commit.gpgSign=false commit --allow-empty -qm next || return
  sha="$(git -C "$checkout" rev-parse HEAD)" || return
  assert_eq "0.2.0-20240204.010203-$sha" "$("$KO_UNDER_TEST" --version)" "next minor snapshot" || return
  assert_eq "$version" "$("$installed" --version)" "installed version should stay fixed" || return
  (
    unset KNOCKOUT_VERSION
    source "$installed"
    assert_eq "$version" "$KNOCKOUT_VERSION" "installed version variable" || return
    assert_eq "$version" "$(bash -c 'printf "%s" "${KNOCKOUT_VERSION-}"')" "exported installed version"
  )
}

t_int_release_workflow() {
  echo "# build stamps the Git version or --next, writes knockout.sh.sha256, release verifies it, drafts only release builds without retesting, can retry a draft upload, puts output/release-notes.md into the draft, and a rebuild keeps it"
  local d root repo archive out err commit version
  case_dir release; d="$CASE_DIR"
  root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)" || return
  repo="$d/repo"
  out="$d/out"
  err="$d/err"
  mkdir -p "$repo/bin" "$repo/scripts" "$d/tools" "$d/work"
  cp -- "$root/scripts/build.sh" "$repo/scripts/build.sh"
  cp -- "$root/scripts/release.sh" "$repo/scripts/release.sh"
  cp -- "$root/bin/knockout.sh" "$repo/bin/knockout.sh"
  printf 'test:\n\t@test "$$RELEASE_TEST_FAIL" != yes\n' >"$repo/Makefile"
  printf '/output/\n' >"$repo/.gitignore"
  git init --template= -qb main "$repo" || return
  git -C "$repo" add . || return
  git -C "$repo" -c user.name=Test -c user.email=test@example.org \
    -c commit.gpgSign=false commit -qm initial || return
  commit="$(git -C "$repo" rev-parse HEAD)" || return

  cat >"$d/tools/git" <<'GIT'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  remote)
    printf '%s\n' 'git remote' >>"$RELEASE_FIXTURE/log"
    printf '%s\n' 'git@github.com:cruftex/knockout.sh.git'
    ;;
  ls-remote)
    printf '%s\n' 'git ls-remote' >>"$RELEASE_FIXTURE/log"
    printf '%s\trefs/heads/main\n' "$RELEASE_COMMIT"
    if [[ -f $RELEASE_FIXTURE/pushed ]]; then
      printf 'tag-object\trefs/tags/v0.1.0\n%s\trefs/tags/v0.1.0^{}\n' "$RELEASE_COMMIT"
    fi
    ;;
  push)
    printf '%s\n' 'git push' >>"$RELEASE_FIXTURE/log"
    touch "$RELEASE_FIXTURE/pushed"
    ;;
  *) exec /usr/bin/git -c user.name=Test -c user.email=test@example.org -c tag.gpgSign=false "$@" ;;
esac
GIT
  cat >"$d/tools/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
printf 'gh %s\n' "$*" >>"$RELEASE_FIXTURE/log"
case "$1 $2" in
  'auth status') printf '%s\n' '  - Token scopes: repo' ;;
  'api --hostname')
    if [[ -f $RELEASE_FIXTURE/published ]]; then
      printf 'false\ttrue\thttps://example.test/release\n'
    elif [[ -f $RELEASE_FIXTURE/uploaded ]]; then
      printf 'true\ttrue\thttps://example.test/draft\n'
    elif [[ -f $RELEASE_FIXTURE/created ]]; then
      printf 'true\tfalse\thttps://example.test/draft\n'
    fi
    ;;
  'release create')
    [[ $* != *' --notes-file '* ]] || cp -- "${@: -1}" "$RELEASE_FIXTURE/notes"
    touch "$RELEASE_FIXTURE/created"
    printf '%s\n' 'https://example.test/draft'
    ;;
  'release edit')
    [[ -f $RELEASE_FIXTURE/created && ${@: -2:1} == --notes-file ]]
    cp -- "${@: -1}" "$RELEASE_FIXTURE/notes"
    printf '%s\n' 'https://example.test/draft-edited'
    ;;
  'release upload')
    [[ $* == *' --clobber '* ]]
    cmp -- "${@: -2:1}" "$RELEASE_ARCHIVE"
    cmp -- "${@: -1}" "$RELEASE_ARCHIVE.sha256"
    if [[ ! -f $RELEASE_FIXTURE/upload-failed ]]; then
      touch "$RELEASE_FIXTURE/upload-failed"
      exit 1
    fi
    touch "$RELEASE_FIXTURE/uploaded"
    ;;
  'release view')
    [[ -f $RELEASE_FIXTURE/created ]]
    if [[ -f $RELEASE_FIXTURE/notes ]]; then
      cat -- "$RELEASE_FIXTURE/notes"
    else
      printf '%s\n' 'generated notes for v0.1.0'
    fi
    ;;
  *) exit 98 ;;
esac
GH
  make_executable "$d/tools/git"
  make_executable "$d/tools/gh"
  export PATH="$d/tools:$PATH" RELEASE_FIXTURE="$d" RELEASE_COMMIT="$commit" TMPDIR="$d/work"

  if RELEASE_TEST_FAIL=yes "$repo/scripts/build.sh" v0.1.0 >"$out" 2>"$err"; then
    fail_msg 'build should fail when tests fail'; return 1
  fi
  assert_contains "$err" "Release tests failed." || return
  if [[ -e $repo/output ]]; then
    fail_msg 'a failed build should leave no output/'; return 1
  fi
  archive="$repo/output/knockout.sh"
  if "$repo/scripts/release.sh" draft >"$out" 2>"$err"; then
    fail_msg 'draft should fail without a build'; return 1
  fi
  assert_contains "$err" "Nothing built in output/" || return
  "$repo/scripts/build.sh" >"$out" || return
  assert_contains "$out" "$archive" || return
  version="$("$repo/bin/knockout.sh" --version)" || return
  [[ $version == 0.1.0-*-"$commit" ]] ||
    { fail_msg "unexpected Git version '$version'"; return 1; }
  assert_contains "$out" "Built $version at $commit" || return
  assert_eq "$version" "$("$archive" --version)" "default build stamps the Git version" || return
  (cd "$repo/output" && sha256sum --quiet -c knockout.sh.sha256) ||
    { fail_msg 'knockout.sh.sha256 should check with sha256sum -c'; return 1; }
  "$repo/scripts/release.sh" verify >"$out" || return
  assert_contains "$out" "Verified $version at $commit" || return
  if "$repo/scripts/release.sh" draft >"$out" 2>"$err"; then
    fail_msg 'draft should reject a snapshot build'; return 1
  fi
  assert_contains "$err" "output/ holds snapshot $version" || return

  "$repo/scripts/build.sh" --next >"$out" || return
  assert_contains "$out" "$archive" || return
  assert_contains "$out" "Built 0.1.0 at $commit" || return
  "$repo/scripts/release.sh" verify >"$out" || return
  assert_contains "$out" "Verified 0.1.0 at $commit" || return
  assert_eq 0.1.0 "$("$archive" --version)" "--next builds the next minor version" || return
  cp -- "$archive" "$d/original"
  printf '# tampered\n' >>"$archive"
  if "$repo/scripts/release.sh" verify >"$out" 2>"$err"; then
    fail_msg 'verify should reject a changed release file'; return 1
  fi
  assert_contains "$err" "Release file checksum changed" || return
  if "$repo/scripts/release.sh" draft >"$out" 2>"$err"; then
    fail_msg 'release should reject a changed release file'; return 1
  fi
  assert_contains "$err" "Release file checksum changed" || return
  if [[ -e "$d/log" || -n "$(git -C "$repo" tag --list)" ]]; then
    fail_msg 'local release steps contacted the remote or created a tag'; return 1
  fi
  cp -- "$d/original" "$archive"
  printf '%064d  knockout.sh\n' 0 >"$archive.sha256.bad"
  cp -- "$archive.sha256" "$d/original.sha256"
  mv -- "$archive.sha256.bad" "$archive.sha256"
  if "$repo/scripts/release.sh" verify >"$out" 2>"$err"; then
    fail_msg 'verify should reject a changed checksum file'; return 1
  fi
  assert_contains "$err" "Release file checksum changed" || return
  cp -- "$d/original.sha256" "$archive.sha256"

  # From here on make test fails: draft must rely on the build's test run.
  export RELEASE_ARCHIVE="$archive" RELEASE_TEST_FAIL=yes

  if "$repo/scripts/release.sh" --next >"$out" 2>"$err"; then
    fail_msg 'release.sh --next is no longer a command'; return 1
  fi
  assert_contains "$err" "See scripts/release.sh --help." || return
  if "$repo/scripts/release.sh" draft >"$out" 2>"$err"; then
    fail_msg 'the simulated upload should fail once'; return 1
  fi
  assert_contains "$err" "Asset upload failed" || return
  "$repo/scripts/release.sh" draft >"$out" || return
  assert_contains "$out" "Draft release v0.1.0: https://example.test/draft" || return
  assert_contains "$out" "generated notes for v0.1.0" "draft prints the generated notes" || return
  assert_contains "$out" "Next:" "draft prints the next steps" || return
  assert_not_contains "$out" "Token scopes" || return
  "$repo/scripts/release.sh" draft >"$out" || return
  assert_contains "$out" "generated notes for v0.1.0" "a rerun prints the notes again" || return
  assert_contains "$out" "Next:" || return
  assert_contains "$out" "Rerun scripts/release.sh draft" "without notes, the next steps say how to put them" || return
  assert_line_count_regex "$d/log" '^gh release create .* --generate-notes$' 1 || return
  assert_not_contains "$d/log" "gh release edit" || return
  : >"$repo/output/release-notes.md"
  if "$repo/scripts/release.sh" draft >"$out" 2>"$err"; then
    fail_msg 'draft should reject empty release notes'; return 1
  fi
  assert_contains "$err" "Empty release notes" || return
  printf '%s\n' '## Highlights' '- notes from the file' >"$repo/output/release-notes.md"
  cp -- "$repo/output/release-notes.md" "$d/notes.expected"
  printf 'stray\n' >"$repo/output/stray"
  RELEASE_TEST_FAIL=no "$repo/scripts/build.sh" --next >"$out" || return
  cmp -- "$d/notes.expected" "$repo/output/release-notes.md" ||
    { fail_msg 'a build should keep output/release-notes.md'; return 1; }
  assert_contains "$repo/output/stray" "stray" "a build should keep other files in output/" || return
  "$repo/scripts/release.sh" verify >"$out" || return
  "$repo/scripts/release.sh" draft >"$out" || return
  assert_contains "$out" "Draft release v0.1.0: https://example.test/draft-edited" "draft prints the URL after the edit" || return
  assert_contains "$out" "Open https://example.test/draft-edited," || return
  assert_line_count_regex "$out" 'example\.test/draft([^-]|$)' 0 || return
  assert_contains "$out" "notes from the file" "a rerun puts output/release-notes.md into the draft" || return
  assert_contains "$out" "(from output/release-notes.md)" || return
  assert_not_contains "$out" "Rerun scripts/release.sh draft" || return
  assert_line_count_regex "$d/log" '^gh release edit v0\.1\.0 .* --notes-file ' 1 || return
  touch "$d/published"
  "$repo/scripts/release.sh" draft >"$out" || return
  assert_contains "$out" "already has a published release for v0.1.0" || return
  assert_not_contains "$out" "Next:" || return
  assert_line_count_regex "$d/log" '^git push$' 1 || return
  assert_line_count_regex "$d/log" '^gh release create ' 1 || return
  assert_line_count_regex "$d/log" '^gh release upload ' 2 || return
  assert_eq "" "$(find "$d/work" -mindepth 1 -maxdepth 1)" "no temporary directories should remain" || return
  assert_eq "output" "$(cd "$repo" && find . -maxdepth 1 -name 'output*' -printf '%P\n')" "only output/ should remain" || return

  git -C "$repo" -c commit.gpgSign=false commit --allow-empty -qm next || return
  if "$repo/scripts/release.sh" verify >"$out" 2>"$err"; then
    fail_msg 'verify should reject a stale prepared commit'; return 1
  fi
  assert_contains "$err" 'differs from HEAD'
}

t_unit_executable_success_and_description() {
  echo "# executable test success and description"
  local d t out err
  case_dir executable-success; d="$CASE_DIR"
  t="$d/pass"
  out="$d/out"
  err="$d/err"

  cat >"$t" <<'SCRIPT'
#!/usr/bin/env bash
printf '# executable test passed\n'
SCRIPT
  make_executable "$t"

  run_unit "$out" "$err" "$t"
  assert_eq "0" "$KO_RC" "successful executable should exit 0" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "1/1 $t" || return
  assert_contains "$out" "-- executable test passed" || return
}

t_unit_non_executable_sh_runs_with_bash() {
  echo "# non-executable .sh runs via bash"
  local d t out err
  case_dir sh-fallback; d="$CASE_DIR"
  t="$d/pass.sh"
  out="$d/out"
  err="$d/err"

  cat >"$t" <<'SCRIPT'
[[ "abc" == a* ]]
printf '# bash fallback worked\n'
SCRIPT

  run_unit "$out" "$err" "$t"
  assert_eq "0" "$KO_RC" "non-executable .sh should run with bash" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "-- bash fallback worked" || return
}

t_unit_rejects_non_executable_non_sh() {
  echo "# non-executable non-.sh is rejected"
  local d t out err
  case_dir rejects-non-runnable; d="$CASE_DIR"
  t="$d/not-runnable.txt"
  out="$d/out"
  err="$d/err"

  printf 'echo no\n' >"$t"

  run_unit "$out" "$err" "$t"
  assert_eq "2" "$KO_RC" "non-runnable file should exit 2" || return
  assert_file_empty "$out" || return
  assert_contains "$err" "ERROR" || return
  assert_contains "$err" "die: file not executable and not .sh: $t" || return
}

t_unit_stderr_marks_failure() {
  echo "# stderr marks test failure"
  local d t out err
  case_dir stderr-failure; d="$CASE_DIR"
  t="$d/stderr-pass"
  out="$d/out"
  err="$d/err"

  cat >"$t" <<'SCRIPT'
#!/usr/bin/env bash
printf 'stdout body\n'
printf 'stderr body\n' >&2
SCRIPT
  make_executable "$t"

  run_unit "$out" "$err" "$t"
  assert_eq "1" "$KO_RC" "stderr output should fail the run" || return
  assert_contains "$err" "ERROR" || return
  assert_contains "$err" "status: 0" || return
  assert_contains "$err" "stdout body" || return
  assert_contains "$err" "stderr body" || return
}

t_unit_nonzero_failure_continues() {
  echo "# nonzero failure reports and continues"
  local d fail pass out err
  case_dir failure-continues; d="$CASE_DIR"
  fail="$d/01_fail"
  pass="$d/02_pass"
  out="$CASE_ROOT/failure-continues.out"
  err="$CASE_ROOT/failure-continues.err"

  cat >"$fail" <<'SCRIPT'
#!/usr/bin/env bash
printf 'bad stdout\n'
exit 7
SCRIPT
  cat >"$pass" <<'SCRIPT'
#!/usr/bin/env bash
printf '# later test still ran\n'
SCRIPT
  make_executable "$fail"
  make_executable "$pass"

  run_unit "$out" "$err" "$d"
  assert_eq "1" "$KO_RC" "suite with failing test should exit 1" || return
  assert_contains "$out" "$fail" || return
  assert_contains "$out" "$pass" || return
  assert_line_count_regex "$out" '^[0-9]+/2 ' "2" || return
  assert_contains "$err" "status: 7" || return
  assert_contains "$err" "bad stdout" || return
}

t_unit_directory_expansion_is_non_recursive() {
  echo "# directory expansion is non-recursive"
  local d top nested out err
  case_dir directory-nonrecursive; d="$CASE_DIR"
  mkdir -p "$d/nested"
  top="$d/top"
  nested="$d/nested/should-not-run"
  out="$CASE_ROOT/directory-nonrecursive.out"
  err="$CASE_ROOT/directory-nonrecursive.err"

  cat >"$top" <<'SCRIPT'
#!/usr/bin/env bash
printf '# top-level file ran\n'
SCRIPT
  cat >"$nested" <<'SCRIPT'
#!/usr/bin/env bash
printf 'nested ran\n' >&2
exit 99
SCRIPT
  make_executable "$top"
  make_executable "$nested"

  run_unit "$out" "$err" "$d"
  assert_eq "0" "$KO_RC" "nested files should not be expanded" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "$top" || return
  assert_not_contains "$out" "$nested" || return
}

t_int_options_verbose_k_d() {
  echo "# run PATH selects a test dir, -v/--verbose one line per test, -vv passes stdout through, -k keeps artifacts, --tap-report/--junit-report write reports"
  local d t out err kept
  case_dir options; d="$CASE_DIR"
  mkdir -p "$d/tests"
  t="$d/tests/pass"
  out="$d/out"
  err="$d/err"

  cat >"$t" <<'SCRIPT'
#!/usr/bin/env bash
printf '# kept artifacts\n'
printf 'visible stdout\n'
SCRIPT
  make_executable "$t"

  run_ko "$out" "$err" -vv -k --tap-report "$d/r.tap" --junit-report "$d/r.xml" run "$d/tests"
  assert_eq "0" "$KO_RC" "-vv -k --tap-report --junit-report run PATH should pass" || return
  assert_contains "$out" "1/1 $t" || return
  assert_contains "$out" "1 tests: 1 passed, 0 failed, 0 skipped, 0 not run, 0 suite errors  " || return
  assert_contains "$d/r.tap" "ok 1 - $t" || return
  assert_contains "$d/r.xml" "<testcase classname=\"$t\"" || return
  assert_contains "$out" "visible stdout" || return
  assert_contains "$out" "-- kept artifacts" || return
  kept="$(sed -n 's/^keeping tmpdir: //p' "$err" | tail -n 1)"
  [[ -n "$kept" ]] || { fail_msg "missing kept tmpdir line"; return 1; }
  [[ -d "$kept" ]] || { fail_msg "kept tmpdir does not exist: $kept"; return 1; }
  find "$kept" -name '*.out' -print -quit | grep -q . || { fail_msg "missing .out artifact"; return 1; }
  find "$kept" -name '*.err' -print -quit | grep -q . || { fail_msg "missing .err artifact"; return 1; }
  find "$kept" -name '*.status' -print -quit | grep -q . || { fail_msg "missing .status artifact"; return 1; }
  rm -rf "$kept"

  run_ko "$out" "$err" run --verbose --verbose "$d/tests"
  assert_eq "0" "$KO_RC" "run --verbose --verbose PATH should pass" || return
  assert_contains "$out" "visible stdout" || return
  assert_file_empty "$err" || return

  run_ko "$out" "$err" -v run -v "$d/tests"
  assert_eq "0" "$KO_RC" "-v run -v PATH should pass" || return
  assert_contains "$out" "visible stdout" || return
  assert_contains "$out" "1/1 $t  " || { fail_msg "-vv should print single test progress"; return 1; }
  assert_file_empty "$err" || return

  local flag
  for flag in -v --verbose; do
    run_ko "$out" "$err" run "$flag" "$d/tests"
    assert_eq "0" "$KO_RC" "run $flag PATH should pass" || return
    assert_contains "$out" "1/1 $t  " || return
    assert_contains "$out" "-- kept artifacts" || return
    assert_not_contains "$out" "visible stdout" || return
  done

  run_ko "$out" "$err" run "$d/tests"
  assert_eq "0" "$KO_RC" "run PATH should pass" || return
  assert_eq "$t  .  Ns" "$(sed -E 's/  [0-9]+\.[0-9]{3}s$/  Ns/' "$out" | head -n 1)" "compact line by default" || return
  assert_not_contains "$out" "1/1 $t" || return
}

t_unit_testsuite_runs_generated_cases() {
  echo "# extensionless .suite generates cases with shell and tab parsing"
  local d suite out err
  case_dir generated-suite; d="$CASE_DIR"
  suite="$d/x.suite"
  out="$d/out"
  err="$d/err"

  cat >"$suite" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -eq 0 ]]; then
  printf '#!testsuite\n'
  printf 'alpha "two words"\n'
  printf 'tabbed\tthree words\tfour\n'
  exit 88
fi

case "$1" in
  alpha)
    [[ "$2" == "two words" ]]
    printf '# alpha generated case\n'
    ;;
  tabbed)
    [[ "$2" == "three words" ]]
    [[ "$3" == "four" ]]
    printf '# tab generated case\n'
    ;;
  *)
    printf 'unexpected generated args: %s\n' "$*" >&2
    exit 9
    ;;
esac
SCRIPT
  make_executable "$suite"

  run_unit "$out" "$err" "$suite"
  assert_eq "0" "$KO_RC" "generated suite should pass" || return
  assert_file_empty "$err" || return
  assert_not_contains "$out" "1/1 $suite  " || return
  assert_contains "$out" "1/2 '$suite::alpha::two words'  " || return
  assert_contains "$out" "-- alpha generated case" || return
  assert_contains "$out" "2/2 '$suite::tabbed::three words::four'  " || return
  assert_contains "$out" "-- tab generated case" || return
}

t_unit_testsuite_description_lines_are_ignored() {
  echo "# testsuite description lines are ignored"
  local d suite out err
  case_dir generated-suite-comments; d="$CASE_DIR"
  suite="$d/x.suite"
  out="$d/out"
  err="$d/err"

  cat >"$suite" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -eq 0 ]]; then
  printf '#!testsuite\n'
  printf '# group heading\n'
  printf 'alpha\n'
  exit 88
fi

case "$1" in
  alpha)
    printf '# alpha generated case\n'
    ;;
  *)
    printf 'unexpected generated args: %s\n' "$*" >&2
    exit 9
    ;;
esac
SCRIPT
  make_executable "$suite"

  run_unit "$out" "$err" "$suite"
  assert_eq "0" "$KO_RC" "description lines in suite output should be ignored" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "1/1 $suite::alpha" || return
  assert_not_contains "$out" "2/2" || return
}

t_int_fn_suite_prints_handler() {
  echo "# fn-suite prints a sourceable handler"
  local dir out err
  case_dir fn-suite-print; dir="$CASE_DIR"
  out="$dir/out"
  err="$dir/err"

  run_ko "$out" "$err" fn-suite
  assert_eq "0" "$KO_RC" "fn-suite should exit 0" || return
  assert_file_empty "$err" || return
  bash -n "$out" || { fail_msg "fn-suite output is not valid bash"; return 1; }
  # shellcheck disable=SC1090
  (source "$out" && declare -F testsuite_main >/dev/null) \
    || { fail_msg "fn-suite output does not define testsuite_main"; return 1; }
}

t_int_fn_suite_sourced_by_suite_without_install() {
  echo "# suite sources fn-suite from the running knockout"
  local dir out err suite
  case_dir fn-suite-source; dir="$CASE_DIR"
  out="$dir/out"
  err="$dir/err"
  mkdir -p "$dir/tests"
  suite="$dir/tests/x.suite.sh"

  cat >"$suite" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
source <(knockout.sh fn-suite)
t_one() { echo "# first"; }
t_two() { echo "# second"; }
t_three() { echo "# third"; }
t_dir() { echo "# dir=$TESTSUITE_DIR"; }
t_env() {
  echo "# env"; echo "path=$PATH"; echo "ko=$(type -P knockout.sh)"
  echo "real=$(readlink -f "$(type -P knockout.sh)")"; echo "ls=$(ls -A "${PATH%%:*}")"
}
testsuite_main "$@"
SCRIPT
  make_executable "$suite"

  # Minimal PATH without any installed knockout: runner must provide itself.
  PATH="/usr/bin:/bin" run_ko "$out" "$err" -v run "$dir/tests"
  assert_eq "0" "$KO_RC" "suite sourcing fn-suite should pass" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "5/5" || return
  assert_contains "$out" "-- third" || return
  assert_contains "$out" "::dir  " || return
  assert_contains "$out" "-- dir=$dir/tests" || return

  # PATH gains only a private dir holding just the knockout.sh link, not the runner's dir.
  PATH="/usr/bin:/bin" run_ko "$out" "$err" -vv run "$suite::env"
  assert_eq "0" "$KO_RC" || return
  local path ko link_dir
  path="$(sed -n 's/^path=//p' "$out")"
  ko="$(sed -n 's/^ko=//p' "$out")"
  link_dir="${path%%:*}"
  assert_eq "$link_dir:/usr/bin:/bin" "$path" "PATH should gain exactly one dir" || return
  assert_eq "$link_dir/knockout.sh" "$ko" "knockout.sh should resolve to the link dir" || return
  assert_eq "$KO_UNDER_TEST" "$(sed -n 's/^real=//p' "$out")" "the link should point to the running copy" || return
  assert_eq "knockout.sh" "$(sed -n 's/^ls=//p' "$out")" "the link dir should hold only knockout.sh" || return
  [[ "$link_dir" != "$(dirname "$KO_UNDER_TEST")" ]] || { fail_msg "the runner's own dir must not be on PATH"; return 1; }
}

t_unit_mixed_run_has_exact_shared_total() {
  echo "# mixed run has exact shared total"
  local dir out err
  case_dir mixed-total; dir="$CASE_DIR"
  out="$dir/out"
  err="$dir/err"

  printf '#!/usr/bin/env bash\necho ok\n' >"$dir/a.sh"
  cat >"$dir/b.suite.sh" <<'SCRIPT'
if [[ "$#" -eq 0 ]]; then printf '#!testsuite\none\ntwo\n'; exit 88; fi
echo "case $1"
SCRIPT
  printf '#!/usr/bin/env bash\necho ok\n' >"$dir/c.sh"

  run_unit "$out" "$err" "$dir/a.sh" "$dir/b.suite.sh" "$dir/c.sh"
  assert_eq "0" "$KO_RC" "mixed run should pass" || return
  assert_file_empty "$err" || return
  assert_not_contains "$out" "1/1 $dir/b.suite.sh  " || return
  assert_contains "$out" "1/4 $dir/a.sh" || return
  assert_contains "$out" "2/4 $dir/b.suite.sh::one" || return
  assert_contains "$out" "3/4 $dir/b.suite.sh::two" || return
  assert_contains "$out" "4/4 $dir/c.sh" || return
}

t_unit_unnamed_suite_output_fails_with_hint() {
  echo "# testsuite output from non-suite name fails with hint"
  local dir out err t
  case_dir unnamed-suite; dir="$CASE_DIR"
  out="$dir/out"
  err="$dir/err"
  t="$dir/sneaky.sh"
  printf '#!/usr/bin/env bash\nprintf "#!testsuite\\none\\n"\nexit 88\n' >"$t"

  run_unit "$out" "$err" "$t"
  assert_eq "1" "$KO_RC" "testsuite output from non-suite name should fail" || return
  assert_contains "$err" "hint: testsuite output from a file not named as testsuite" || return
  assert_not_contains "$out" "::" || return
}

t_unit_broken_listing_fails_and_continues() {
  echo "# broken suite listings fail and the run continues"
  local dir out err
  case_dir broken-listing; dir="$CASE_DIR"
  out="$dir/out"
  err="$dir/err"

  printf 'echo "no marker"\nexit 0\n' >"$dir/nomarker.suite.sh"
  printf 'printf "#!testsuite\\none\\n"; echo oops >&2; exit 88\n' >"$dir/noisy.suite.sh"
  printf 'echo ok\n' >"$dir/plain.sh"

  run_unit "$out" "$err" "$dir/nomarker.suite.sh" "$dir/noisy.suite.sh" "$dir/plain.sh"
  assert_eq "1" "$KO_RC" "broken listings should fail the run" || return
  assert_contains "$err" "test: $dir/nomarker.suite.sh" || return
  assert_contains "$err" "test: $dir/noisy.suite.sh" || return
  assert_contains "$err" "hint: testsuite listing must exit 88" || return
  assert_contains "$out" "1/1 $dir/plain.sh" || return
  assert_not_contains "$out" "::" || return
}

t_int_project_mode_discovers_test_dirs() {
  echo "# discover runs test dirs below cwd"
  local d out err here
  case_dir project-mode; d="$CASE_DIR"
  out="$d/out"
  err="$d/err"
  mkdir -p "$d/proj/knockout-tests" "$d/proj/sub" "$d/proj/.hidden/knockout-tests" "$d/proj/plain"
  printf 'echo a\n' >"$d/proj/knockout-tests/a.sh"
  : >"$d/proj/sub/.knockout-tests"
  printf 'echo b\n' >"$d/proj/sub/b.sh"
  printf 'echo c >&2; exit 1\n' >"$d/proj/.hidden/knockout-tests/c.sh"
  printf 'echo p >&2; exit 1\n' >"$d/proj/plain/p.sh"

  here="$PWD"
  cd "$d/proj"
  run_ko "$out" "$err" -v discover
  cd "$here"
  assert_eq "0" "$KO_RC" "project mode should pass" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "1/2 knockout-tests/a.sh" || return
  assert_contains "$out" "2/2 sub/b.sh" || return
  assert_not_contains "$out" ".knockout-tests" || return
}

t_unit_marker_file_is_not_a_test() {
  echo "# marker file in a test dir is not a test"
  local d out err
  case_dir marker-ignored; d="$CASE_DIR"
  out="$d/out"
  err="$d/err"
  mkdir -p "$d/t"
  : >"$d/t/.knockout-tests"
  printf 'echo ok\n' >"$d/t/ok.sh"

  run_unit "$out" "$err" "$d/t"
  assert_eq "0" "$KO_RC" "explicit dir with marker should pass" || return
  assert_file_empty "$err" || return
  assert_contains "$out" "1/1 $d/t/ok.sh" || return
}

write_fn_suite() {
  # $1 path; stdin: body (t_* functions and top-level code). The handler is
  # embedded from the sourced knockout (no knockout process per fixture run);
  # t_int_fn_suite_sourced_by_suite_without_install covers `knockout.sh fn-suite`.
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
    print_fn_suite
    cat
    printf 'testsuite_main "$@"\n'
  } >"$1"
}

normalize_run() {
  # Strip timings and the suite file name so forked, turbo and worker runs compare equal.
  sed -E 's/  [0-9]+\.[0-9]+s/  Ns/; s#[^ ]*/s\.(turbo\.|worker\.)?suite\.sh#SUITE#g' "$1"
}

t_unit_turbo_matches_forked() {
  echo "# turbo suite reports exactly like a forked suite"
  local d body
  case_dir turbo-golden; d="$CASE_DIR"
  read -r -d '' body <<'BODY' || true
t_pass() { echo "# passes"; echo "args: $*"; }
t_fail() { echo "# fails"; echo "boom" >&2; }
t_spaces() { echo "# spaces"; [[ "$1" == "a b" && "$2" == "c" ]]; }
t_status() { echo "# status"; return 3; }
d_pass() { echo x; }
d_spaces() { echo '"a b" c'; }
BODY
  write_fn_suite "$d/s.suite.sh" <<<"$body"
  write_fn_suite "$d/s.turbo.suite.sh" <<<"$body"

  run_unit "$d/f.out" "$d/f.err" "$d/s.suite.sh"
  local forked_status="$KO_RC"
  run_unit "$d/t.out" "$d/t.err" "$d/s.turbo.suite.sh"
  assert_eq "$forked_status" "$KO_RC" "turbo exit status should match forked" || return
  assert_eq "1" "$KO_RC" "suite with failures should fail" || return
  assert_eq "$(normalize_run "$d/f.out")" "$(normalize_run "$d/t.out")" "turbo stdout should match forked" || return
  assert_eq "$(normalize_run "$d/f.err")" "$(normalize_run "$d/t.err")" "turbo error report should match forked" || return
  assert_contains "$d/t.out" "3/4 '$d/s.turbo.suite.sh::spaces::a b::c'" || return
  KO_COMPACT=1 run_unit "$d/fc.out" "$d/fc.err" "$d/s.suite.sh"
  KO_COMPACT=1 run_unit "$d/tc.out" "$d/tc.err" "$d/s.turbo.suite.sh"
  assert_eq "$(normalize_run "$d/fc.out")" "$(normalize_run "$d/tc.out")" "compact turbo stdout should match forked" || return
  assert_eq "$(normalize_run "$d/fc.err")" "$(normalize_run "$d/tc.err")" "compact turbo error report should match forked" || return
}

t_unit_fn_suite_data_provider_lists_rows() {
  echo "# fn-suite d_NAME provides the cases of t_NAME, one line each (forked and turbo)"
  local d body
  case_dir data-provider; d="$CASE_DIR"
  read -r -d '' body <<'BODY' || true
t_x() { echo "# x $*"; [[ "$1" != b || "$2" != 2 ]] || { echo "b 2 fails" >&2; return 1; }; }
d_x() {
  local a n
  for a in a b; do for n in 1 2; do echo "$a $n"; done; done
  printf 'tab\tw x\n'
}
t_y() { echo "# y"; }
BODY
  write_fn_suite "$d/s.suite.sh" <<<"$body"
  write_fn_suite "$d/s.turbo.suite.sh" <<<"$body"

  local listing rc=0 loc_x loc_y
  listing="$(bash "$d/s.suite.sh")" || rc=$?
  assert_eq "88" "$rc" "listing should exit 88" || return
  loc_x="#@ $d/s.suite.sh:$(grep -n '^t_x()' "$d/s.suite.sh" | cut -d: -f1)"
  loc_y="#@ $d/s.suite.sh:$(grep -n '^t_y()' "$d/s.suite.sh" | cut -d: -f1)"
  assert_eq "#!testsuite
$loc_x
x a 1
$loc_x
x a 2
$loc_x
x b 1
$loc_x
x b 2
$loc_x
x	tab	w x
$loc_y
y" "$listing" "listing should expand the provider rows" || return

  run_unit "$d/f.out" "$d/f.err" "$d/s.suite.sh"
  assert_eq "1" "$KO_RC" "the failing row should fail the run" || return
  assert_contains "$d/f.out" "1/6 $d/s.suite.sh::x::a::1  " || return
  assert_contains "$d/f.out" "4/6 $d/s.suite.sh::x::b::2  " || return
  assert_contains "$d/f.out" "5/6 '$d/s.suite.sh::x::tab::w x'  " || return
  assert_contains "$d/f.out" "-- x tab w x" || return
  assert_contains "$d/f.out" "6/6 $d/s.suite.sh::y  " || return
  assert_contains "$d/f.err" "test: $d/s.suite.sh::x::b::2" || return
  assert_not_contains "$d/f.err" "rerun" || return

  run_unit "$d/t.out" "$d/t.err" "$d/s.turbo.suite.sh"
  assert_eq "1" "$KO_RC" "turbo exit status should match forked" || return
  assert_eq "$(normalize_run "$d/f.out")" "$(normalize_run "$d/t.out")" "turbo stdout should match forked" || return
  assert_eq "$(normalize_run "$d/f.err")" "$(normalize_run "$d/t.err")" "turbo error report should match forked" || return
}

t_unit_fn_suite_data_provider_empty_tab_field() {
  echo "# an empty TAB field of a provider line is an empty argument (forked and turbo)"
  local d body
  case_dir data-provider-empty; d="$CASE_DIR"
  read -r -d '' body <<'BODY' || true
t_x() { echo "# x $#"; [[ $# == 3 && "$1" == e && -z "$2" && "$3" == z ]] || { echo "args: $*" >&2; return 1; }; }
d_x() { printf '%s\n' $'e\t\tz'; }
BODY
  write_fn_suite "$d/s.suite.sh" <<<"$body"
  write_fn_suite "$d/s.turbo.suite.sh" <<<"$body"
  run_unit "$d/f.out" "$d/f.err" "$d/s.suite.sh"
  assert_eq "0" "$KO_RC" "the empty field should reach the test" || return
  assert_contains "$d/f.out" "1/1 $d/s.suite.sh::x::e::::z  " || return
  run_unit "$d/t.out" "$d/t.err" "$d/s.turbo.suite.sh"
  assert_eq "0" "$KO_RC" "turbo should pass the empty field too" || return
  assert_eq "$(normalize_run "$d/f.out")" "$(normalize_run "$d/t.out")" "turbo stdout should match forked" || return
}

t_unit_fn_suite_data_provider_errors() {
  echo "# a d_NAME provider that fails, prints no case, varies its argument count, prints an unparsable line, or has no t_NAME fails the listing"
  local d name
  case_dir data-provider-errors; d="$CASE_DIR"
  write_fn_suite "$d/empty.suite.sh" <<'BODY'
t_e() { :; }
d_e() { :; }
BODY
  write_fn_suite "$d/failing.suite.sh" <<'BODY'
t_f() { :; }
d_f() { echo a; false; echo b; }
BODY
  write_fn_suite "$d/orphan.suite.sh" <<'BODY'
t_ok() { :; }
d_z() { echo q; }
BODY
  write_fn_suite "$d/arity.suite.sh" <<'BODY'
t_a() { :; }
d_a() { printf '%s\n' one 'two words'; }
BODY
  write_fn_suite "$d/unparsable.suite.sh" <<'BODY'
t_u() { :; }
d_u() { echo ok; echo "'open"; }
BODY
  write_fn_suite "$d/tabs.suite.sh" <<'BODY'
t_t() { :; }
d_t() { printf '%s\n' $'a\tb' $'a\t\tb'; }
BODY
  for name in empty failing orphan arity unparsable tabs; do
    KO_COMPACT=1 run_unit "$d/$name.out" "$d/$name.err" "$d/$name.suite.sh"
    assert_eq "1" "$KO_RC" "$name provider should fail the run" || return
    assert_contains "$d/$name.out" "$d/$name.suite.sh  E  " || return
  done
  assert_contains "$d/empty.err" "Error: data provider d_e printed no case" || return
  assert_contains "$d/failing.err" "Error: data provider d_f failed with status 1" || return
  assert_contains "$d/orphan.err" "Error: data provider d_z has no test function t_z" || return
  assert_contains "$d/arity.err" "Error: data provider d_a: line 2 has 2 arguments, line 1 has 1: two words" || return
  assert_contains "$d/unparsable.err" "Error: data provider d_u: line 2 cannot be parsed: 'open" || return
  assert_contains "$d/tabs.err" "Error: data provider d_t: line 2 has 3 arguments, line 1 has 2" || return
}

t_unit_select_cases() {
  echo "# run FILE::NAME[::ARG...] selects cases by designation prefix (forked, turbo, worker)"
  local d body s
  case_dir select-cases; d="$CASE_DIR"
  read -r -d '' body <<'BODY' || true
t_x() { echo "# x $*"; }
d_x() { printf '%s\n' 'a 1' 'a 2' 'b 2' $'tab\tw x'; }
t_y() { echo "# y"; }
BODY
  write_fn_suite "$d/s.suite.sh" <<<"$body"
  write_fn_suite "$d/s.turbo.suite.sh" <<<"$body"
  write_fn_suite "$d/s.worker.suite.sh" <<<"$body"$'\n'"$(worker_loop)"
  s="$d/s.suite.sh"

  run_unit "$d/1.out" "$d/1.err" "$s::x"
  assert_eq "0" "$KO_RC" "name selector should pass" || return
  assert_line_count_regex "$d/1.out" '^[0-9]+/4 ' 4 || return
  assert_not_contains "$d/1.out" "::y" || return

  run_unit "$d/2.out" "$d/2.err" "$s::x::a"
  assert_contains "$d/2.out" "1/2 $s::x::a::1  " || return
  assert_contains "$d/2.out" "2/2 $s::x::a::2  " || return

  run_unit "$d/3.out" "$d/3.err" "$s::x::a::1"
  assert_line_count_regex "$d/3.out" '^1/1 ' 1 || return

  # The printed designation, pasted into a shell (unquoted by it), selects its case.
  run_unit "$d/4.out" "$d/4.err" "$s::x::tab"
  assert_contains "$d/4.out" "1/1 '$s::x::tab::w x'  " || return
  eval "run_unit \"\$d/5.out\" \"\$d/5.err\" '$s::x::tab::w x'"
  assert_contains "$d/5.out" "1/1 '$s::x::tab::w x'  " || return

  # Several selectors of one suite: listed and run once, in listing order.
  run_unit "$d/6.out" "$d/6.err" "$s::y" "$s::x::b::2"
  assert_contains "$d/6.out" "1/2 $s::x::b::2  " || return
  assert_contains "$d/6.out" "2/2 $s::y  " || return

  run_unit "$d/t.out" "$d/t.err" "$d/s.turbo.suite.sh::x::a"
  assert_eq "$(normalize_run "$d/2.out")" "$(normalize_run "$d/t.out")" "turbo selection should match forked" || return
  run_unit "$d/w.out" "$d/w.err" "$d/s.worker.suite.sh::x::a"
  assert_eq "$(normalize_run "$d/2.out")" "$(normalize_run "$d/w.out")" "worker selection should match forked" || return
}

t_unit_select_cases_errors() {
  echo "# a selector that matches no case, names no testsuite or a missing file is a die"
  local d
  case_dir select-errors; d="$CASE_DIR"
  write_fn_suite "$d/s.suite.sh" <<'BODY'
t_x() { echo "# x $*"; }
d_x() { echo 'a 1'; }
BODY
  printf 'echo ok\n' >"$d/plain.sh"

  run_unit "$d/1.out" "$d/1.err" "$d/s.suite.sh::nope"
  assert_eq "2" "$KO_RC" "no match should exit 2" || return
  assert_contains "$d/1.err" "die: no test matches: $d/s.suite.sh::nope" || return
  run_unit "$d/2.out" "$d/2.err" "$d/s.suite.sh::x::a::"
  assert_eq "2" "$KO_RC" "an empty last segment matches only an empty argument" || return
  run_unit "$d/3.out" "$d/3.err" "$d/s.suite.sh::x::a::1::2"
  assert_eq "2" "$KO_RC" "a longer selector than the case should not match" || return
  run_unit "$d/4.out" "$d/4.err" "$d/s.suite.sh::x::a" "$d/s.suite.sh::nope"
  assert_eq "2" "$KO_RC" "one unmatched selector should die" || return
  run_unit "$d/5.out" "$d/5.err" "$d/plain.sh::x"
  assert_eq "2" "$KO_RC" "a plain test file has no cases" || return
  assert_contains "$d/5.err" "die: not a testsuite: $d/plain.sh" || return
  run_unit "$d/6.out" "$d/6.err" "$d/missing.suite.sh::x"
  assert_eq "2" "$KO_RC" "missing suite" || return
  assert_contains "$d/6.err" "die: path not found: $d/missing.suite.sh" || return
}

t_unit_vvv_traces_fn_suite_cases() {
  echo "# -vvv traces fn-suite cases (forked and turbo) to the runner's stderr, not to the case's stderr"
  local d f
  case_dir vvv-trace; d="$CASE_DIR"
  write_fn_suite "$d/s.suite.sh" <<'BODY'
t_x() { echo "# traced"; echo hi-forked; }
BODY
  write_fn_suite "$d/s.turbo.suite.sh" <<'BODY'
t_x() { echo "# traced"; echo hi-turbo; }
BODY
  KO_VERBOSE=3 run_unit "$d/out" "$d/err" "$d/s.suite.sh" "$d/s.turbo.suite.sh"
  assert_eq "0" "$KO_RC" "traced cases should pass: the trace is not the case's stderr" || return
  assert_contains "$d/err" "+ echo hi-forked" || return
  assert_contains "$d/err" "+ echo hi-turbo" || return
  assert_not_contains "$d/err" "compgen" "the listing is not traced" || return
  assert_contains "$d/out" "2/2 $d/s.turbo.suite.sh::x" || return
  KO_VERBOSE=2 run_unit "$d/out" "$d/err" "$d/s.suite.sh" "$d/s.turbo.suite.sh"
  assert_eq "0" "$KO_RC" || return
  assert_not_contains "$d/err" "+ echo" "-vv does not trace" || return
  KNOCKOUT_XTRACE_FD=2 KO_VERBOSE=1 run_unit "$d/out" "$d/err" "$d/s.suite.sh" "$d/s.turbo.suite.sh"
  assert_eq "0" "$KO_RC" "an inherited KNOCKOUT_XTRACE_FD is dropped without -vvv" || return
  assert_not_contains "$d/err" "+ echo" || return
}

t_unit_turbo_isolates_cases() {
  echo "# turbo suite isolates cases in subshells"
  local d
  case_dir turbo-isolation; d="$CASE_DIR"
  write_fn_suite "$d/i.turbo.suite.sh" <<'BODY'
echo sourced >>"$(dirname "${BASH_SOURCE[0]}")/count"
t_a_set() { SHARED=changed; cd /; echo "# a"; }
t_b_check() { echo "# b"; [[ "${SHARED:-unset}" == unset && "$PWD" != / ]]; }
t_c_exit() { echo "# c"; exit 3; }
t_d_after() { echo "# d"; }
BODY

  run_unit "$d/out" "$d/err" "$d/i.turbo.suite.sh"
  assert_eq "1" "$KO_RC" "exit 3 in one case should fail the run" || return
  assert_contains "$d/out" "4/4 $d/i.turbo.suite.sh::d_after" || return
  assert_contains "$d/err" "test: $d/i.turbo.suite.sh::c_exit" || return
  assert_not_contains "$d/err" "b_check" || return
  # Sourced once for the listing (phase L) and once by the turbo worker.
  assert_eq "2" "$(wc -l <"$d/count")" "top-level code should run once per worker, not per case" || return
}

t_unit_compact_progress() {
  echo "# compact progress: one line per file with a mark per test, error reports after the line, no listing lines"
  local d
  case_dir compact; d="$CASE_DIR"
  printf 'exit 0\n' >"$d/a.sh"
  write_fn_suite "$d/b.suite.sh" <<'BODY'
t_1ok() { :; }
t_2bad() { echo boom >&2; }
t_3skip() { exit 77; }
BODY
  printf 'echo "#!testsuite"\n' >"$d/c.suite.sh"
  write_fn_suite "$d/d.turbo.suite.sh" <<'BODY'
t_one() { :; }
t_two() { :; }
[[ "$#" -eq 0 && "${BASH_SOURCE[0]}" == "$0" ]] || { echo "setup broke" >&2; false; }
BODY

  KO_COMPACT=1 run_unit "$d/out" "$d/err" "$d/a.sh" "$d/b.suite.sh" "$d/c.suite.sh" "$d/d.turbo.suite.sh"
  assert_eq "1" "$KO_RC" "failures should fail the run" || return
  assert_eq "$d/a.sh  .  Ns
$d/b.suite.sh  .Fs  Ns
$d/c.suite.sh  E  Ns
$d/d.turbo.suite.sh  E--  Ns" "$(sed -E 's/  [0-9]+\.[0-9]{3}s$/  Ns/' "$d/out" | head -n 4)" "one line per file with marks" || return
  assert_contains "$d/err" "test: $d/b.suite.sh::2bad" || return

  # Combined stream: the error report comes after the completed file line.
  mkdir -p "$d/kt"
  (
    set -euo pipefail
    VERBOSE=0
    init_run "$d/kt"
    run_paths "$d/b.suite.sh"
  ) >"$d/all" 2>&1 </dev/null || true
  assert_eq "$d/b.suite.sh  .Fs  Ns|ERROR" \
    "$(sed -E 's/  [0-9]+\.[0-9]{3}s$/  Ns/' "$d/all" | head -n 2 | paste -sd'|')" "error report after the file line" || return
}

t_unit_turbo_source_failure() {
  echo "# turbo suite source failure skips its tests"
  local d
  case_dir turbo-source-fail; d="$CASE_DIR"
  write_fn_suite "$d/bad.turbo.suite.sh" <<'BODY'
t_one() { echo "# one"; }
t_two() { echo "# two"; }
[[ "$#" -eq 0 && "${BASH_SOURCE[0]}" == "$0" ]] || { echo "setup broke" >&2; false; }
BODY
  printf 'echo ok\n' >"$d/after.sh"

  run_unit "$d/out" "$d/err" "$d/bad.turbo.suite.sh" "$d/after.sh"
  assert_eq "1" "$KO_RC" "source failure should fail the run" || return
  assert_contains "$d/err" "hint: turbo suite failed while being sourced; its 2 tests were not run" || return
  assert_contains "$d/err" "setup broke" || return
  assert_not_contains "$d/out" "::one" || return
  assert_contains "$d/out" "3/3 $d/after.sh" || return
}

# Prints a bash worker loop for fixture suites: with KNOCKOUT_WORKER=1 it runs
# each case line in a subshell, writes PREFIX.out/.err/.status, reports "IDX 0.001".
worker_loop() {
  cat <<'LOOP'
if [[ "${KNOCKOUT_WORKER:-}" == 1 ]]; then
  echo "#!worker"
  while IFS=$'\t' read -r idx prefix line; do
    eval "args=($line)"
    st=0
    ( "t_${args[0]}" "${args[@]:1}" ) </dev/null >"$prefix.out" 2>"$prefix.err" || st=$?
    echo "$st" >"$prefix.status"
    echo "$idx 0.001"
  done
  exit 0
fi
LOOP
}

t_unit_worker_matches_forked() {
  echo "# worker suite reports exactly like a forked suite"
  local d body
  case_dir worker-golden; d="$CASE_DIR"
  read -r -d '' body <<'BODY' || true
t_pass() { echo "# passes"; echo "args: $*"; }
t_fail() { echo "# fails"; echo "boom" >&2; }
t_spaces() { echo "# spaces"; [[ "$1" == "a b" && "$2" == "c" ]]; }
t_status() { echo "# status"; return 3; }
if (( $# == 0 )) && [[ -z "${KNOCKOUT_WORKER:-}" ]]; then
  printf '#!testsuite\npass x\nfail\nspaces "a b" c\nstatus\n'; exit 88
fi
BODY
  body+=$'\n'"$(worker_loop)"
  write_fn_suite "$d/s.suite.sh" <<<"$body"
  write_fn_suite "$d/s.worker.suite.sh" <<<"$body"

  run_unit "$d/f.out" "$d/f.err" "$d/s.suite.sh"
  local forked_status="$KO_RC"
  run_unit "$d/w.out" "$d/w.err" "$d/s.worker.suite.sh"
  assert_eq "1" "$forked_status" "suite with failures should fail" || return
  assert_eq "$forked_status" "$KO_RC" "worker exit status should match forked" || return
  assert_eq "$(normalize_run "$d/f.out")" "$(normalize_run "$d/w.out")" "worker stdout should match forked" || return
  assert_eq "$(normalize_run "$d/f.err")" "$(normalize_run "$d/w.err")" "worker error report should match forked" || return
  assert_contains "$d/w.out" "3/4 '$d/s.worker.suite.sh::spaces::a b::c'  0.001s  -- spaces" || return
}

t_unit_worker_gets_cases_on_stdin() {
  echo "# worker suite gets KNOCKOUT_WORKER=1 and INDEX<TAB>PREFIX<TAB>LINE on stdin"
  local d
  case_dir worker-stdin; d="$CASE_DIR"
  printf 'echo ok\n' >"$d/a.sh"
  write_fn_suite "$d/w.worker.suite.sh" <<'BODY'
t_one() { echo "# one"; }
t_two() { echo "# two"; }
if [[ "${KNOCKOUT_WORKER:-}" == 1 ]]; then
  echo "#!worker"
  while IFS= read -r line; do
    printf '%s\n' "$line" >>"$(dirname "$0")/seen"
    idx="${line%%$'\t'*}" rest="${line#*$'\t'}"
    prefix="${rest%%$'\t'*}"
    : >"$prefix.out"; : >"$prefix.err"; echo 0 >"$prefix.status"
    echo "$idx 0.001"
  done
  exit 0
fi
if (( $# == 0 )); then printf '#!testsuite\none\ntwo\tx y\n'; exit 88; fi
BODY

  run_unit "$d/out" "$d/err" "$d/a.sh" "$d/w.worker.suite.sh"
  assert_eq "0" "$KO_RC" "worker run should pass" || return
  assert_file_empty "$d/err" || return
  assert_eq "2" "$(wc -l <"$d/seen")" "one stdin line per case" || return
  assert_eq "2" "$(cut -f1 "$d/seen" | head -1)" "index continues the shared counter" || return
  assert_eq "/" "$(cut -f2 "$d/seen" | head -1 | cut -c1)" "prefix should be absolute" || return
  assert_eq "one" "$(cut -f3- "$d/seen" | head -1)" "line should be passed verbatim" || return
  assert_eq $'two\tx y' "$(cut -f3- "$d/seen" | tail -1)" "TABs in the line should be kept" || return
  assert_contains "$d/out" "3/3 '$d/w.worker.suite.sh::two::x y'  0.001s" || return
}

t_unit_worker_setup_failure() {
  echo "# worker suite without #!worker line skips its tests"
  local d
  case_dir worker-setup-fail; d="$CASE_DIR"
  write_fn_suite "$d/bad.worker.suite.sh" <<'BODY'
t_one() { echo "# one"; }
t_two() { echo "# two"; }
[[ -z "${KNOCKOUT_WORKER:-}" ]] || { echo "setup broke" >&2; exit 4; }
BODY
  printf 'echo ok\n' >"$d/after.sh"

  run_unit "$d/out" "$d/err" "$d/bad.worker.suite.sh" "$d/after.sh"
  assert_eq "1" "$KO_RC" "setup failure should fail the run" || return
  assert_contains "$d/err" 'hint: worker suite printed no "#!worker" line; its 2 tests were not run' || return
  assert_contains "$d/err" "status: 4" || return
  assert_contains "$d/err" "setup broke" || return
  assert_not_contains "$d/out" "::one" || return
  assert_contains "$d/out" "3/3 $d/after.sh" || return
}

t_unit_worker_aborts_early() {
  echo "# worker suite that stops early reports the rest as not run"
  local d
  case_dir worker-abort; d="$CASE_DIR"
  write_fn_suite "$d/w.worker.suite.sh" <<BODY
t_one() { echo "# one"; }
t_two() { echo "# two"; }
t_three() { echo "# three"; exit 1; }
t_after() { echo "# after"; }
$(worker_loop | sed 's/^    echo "\$idx 0.001"$/&; [[ "\$st" -eq 0 ]] || exit 1/')
BODY

  run_unit "$d/out" "$d/err" "$d/w.worker.suite.sh"
  assert_eq "1" "$KO_RC" "aborted worker should fail the run" || return
  assert_contains "$d/out" "1/4 $d/w.worker.suite.sh::after" || return
  assert_contains "$d/out" "3/4 $d/w.worker.suite.sh::three" || return
  assert_contains "$d/err" "hint: worker suite must report every test, write no stderr and exit 0" || return
  assert_contains "$d/err" "test: $d/w.worker.suite.sh::two" || return
  assert_contains "$d/err" "hint: worker aborted before this test ran" || return
}

t_unit_worker_stderr_fails_suite() {
  echo "# worker suite stderr fails the suite file"
  local d
  case_dir worker-stderr; d="$CASE_DIR"
  write_fn_suite "$d/w.worker.suite.sh" <<BODY
t_one() { echo "# one"; }
[[ -z "\${KNOCKOUT_WORKER:-}" ]] || echo "worker noise" >&2
$(worker_loop)
BODY

  run_unit "$d/out" "$d/err" "$d/w.worker.suite.sh"
  assert_eq "1" "$KO_RC" "worker stderr should fail the run" || return
  assert_contains "$d/out" "1/1 $d/w.worker.suite.sh::one" || return
  assert_contains "$d/err" "test: $d/w.worker.suite.sh" || return
  assert_contains "$d/err" "worker noise" || return
}

t_unit_worker_unexpected_report() {
  echo "# worker suite with an unexpected report line fails"
  local d
  case_dir worker-bad-report; d="$CASE_DIR"
  write_fn_suite "$d/w.worker.suite.sh" <<BODY
t_one() { echo "# one"; }
t_two() { echo "# two"; }
$(worker_loop | sed 's/^  echo "#!worker"$/&; echo "stray output"/')
BODY

  run_unit "$d/out" "$d/err" "$d/w.worker.suite.sh"
  assert_eq "1" "$KO_RC" "unexpected report should fail the run" || return
  assert_contains "$d/err" "hint: unexpected worker report: stray output" || return
  assert_contains "$d/err" "test: $d/w.worker.suite.sh::one" || return
  assert_not_contains "$d/out" "::one" || return
}

t_unit_python3_unittest_worker() {
  echo "# knockout.sh python3-unittest runs unittest tests as a worker suite"
  local d s
  case_dir py-unittest; d="$CASE_DIR"
  mkdir -p "$d/proj/tests" "$d/proj/knockout-tests"
  printf 'def twice(x):\n    return 2 * x\n' >"$d/proj/mod.py"
  : >"$d/proj/tests/__init__.py"
  cat >"$d/proj/tests/test_mod.py" <<'PYTEST'
import logging
import sys
import unittest

import mod


def setUpModule():
    global MODULE_READY
    MODULE_READY = True


class ModTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.class_ready = True

    def test_a_pass(self):
        """twice doubles"""
        self.assertEqual(mod.twice(2), 4)

    def test_b_fail(self):
        self.assertEqual(mod.twice(2), 5)

    @unittest.skip("not now")
    def test_c_skip(self):
        pass

    def test_d_fixtures(self):
        self.assertTrue(self.class_ready and MODULE_READY)

    def test_e_stderr(self):
        logging.warning("a logged warning")
        print("plain stderr", file=sys.stderr)

    def test_f_subtest(self):
        for i in range(3):
            with self.subTest(i=i):
                self.assertNotEqual(i, 1)

    @unittest.expectedFailure
    def test_g_xfail(self):
        self.fail()
PYTEST
  printf '%s\n' 'cd "$(dirname "$0")/.." && exec knockout.sh python3-unittest discover -s tests -t . "$@"' \
    >"$d/proj/knockout-tests/u.worker.suite.sh"

  run_unit "$d/out" "$d/err" "$d/proj/knockout-tests"
  s="$d/proj/knockout-tests/u.worker.suite.sh::tests.test_mod.ModTest"
  assert_eq "1" "$KO_RC" "failing unittest should fail the run" || return
  assert_contains "$d/out" "1/7 ${s}.test_a_pass" || return
  assert_contains "$d/out" "-- twice doubles" || return
  assert_contains "$d/out" "3/7 ${s}.test_c_skip  " || return
  assert_line_count_regex "$d/out" '::tests\.test_mod\.ModTest\.test_c_skip  [0-9.]+s  SKIP$' 1 || return
  assert_contains "$d/err" "test: ${s}.test_b_fail" || return
  assert_contains "$d/err" "AssertionError: 4 != 5" || return
  assert_contains "$d/err" "FAIL: test_f_subtest (tests.test_mod.ModTest.test_f_subtest) (i=1)" || return
  # Exactly the two real failures: fixtures ran, stderr output and xfail don't fail.
  assert_line_count_regex "$d/err" '^test: ' 2 || return
  assert_eq "" "$(find "$d/proj" -name __pycache__)" "no bytecode should be written" || return
}

t_unit_testsuite_dir() {
  echo "# TESTSUITE_DIR is the suite's absolute dir (forked, turbo, standalone, any cwd)"
  local d f here
  case_dir testsuite-dir; d="$CASE_DIR"
  mkdir -p "$d/proj/test" "$d/other"
  printf 'greet() { echo "hello $1"; }\n' >"$d/proj/lib.sh"
  for f in "$d/proj/test/a.suite.sh" "$d/proj/test/a.turbo.suite.sh"; do
    write_fn_suite "$f" <<'BODY'
source "$TESTSUITE_DIR/../lib.sh"
t_greet() { echo "# dir=$TESTSUITE_DIR"; [[ "$(greet x)" == "hello x" ]]; }
t_no_leak() { [[ -z "${__ko_f+set}" ]]; }
BODY
  done

  here="$PWD"
  cd "$d"
  run_unit "$d/out" "$d/err" proj/test
  cd "$here"
  assert_eq "0" "$KO_RC" "suites loading lib via TESTSUITE_DIR should pass" || return
  assert_file_empty "$d/err" || return
  assert_line_count_regex "$d/out" "::greet  [0-9.]+s  -- dir=$d/proj/test\$" 2 || return

  cd "$d/proj/test"
  bash a.suite.sh greet >"$d/standalone.out" 2>&1 || true
  cd "$d/other"
  bash ../proj/test/a.suite.sh greet >>"$d/standalone.out" 2>&1 || true
  cd "$here"
  # Absolute, but not canonical when called via "..": compare resolved dirs.
  local line n=0
  while IFS= read -r line; do
    [[ "$line" == "# dir=/"* ]] || continue
    assert_eq "$d/proj/test" "$(cd "${line#\# dir=}" && pwd)" "TESTSUITE_DIR should resolve to the suite dir" || return
    n=$((n + 1))
  done <"$d/standalone.out"
  assert_eq "2" "$n" "both standalone runs should print an absolute dir" || return
}

t_unit_skip_exit_77() {
  echo "# exit 77 without stderr is SKIP (plain, suite, turbo); with stderr it fails"
  local d f
  case_dir skip77; d="$CASE_DIR"
  printf 'echo "# plain skip"; exit 77\n' >"$d/a.sh"
  for f in "$d/s.suite.sh" "$d/s.turbo.suite.sh"; do
    write_fn_suite "$f" <<'BODY'
t_skipped() { echo "# case skip"; exit 77; }
t_ok() { echo "# ok"; }
BODY
  done

  run_unit "$d/out" "$d/err" "$d/a.sh" "$d/s.suite.sh" "$d/s.turbo.suite.sh"
  assert_eq "0" "$KO_RC" "skipped tests should not fail the run" || return
  assert_file_empty "$d/err" || return
  assert_contains "$d/out" "$d/a.sh  " || return
  assert_line_count_regex "$d/out" '  [0-9.]+s  SKIP  -- (plain|case) skip$' 3 || return
  assert_line_count_regex "$d/out" 'SKIP' 3 || return

  printf 'echo "# noisy"; echo oops >&2; exit 77\n' >"$d/b.sh"
  run_unit "$d/out2" "$d/err2" "$d/b.sh"
  assert_eq "1" "$KO_RC" "exit 77 with stderr should fail" || return
  assert_not_contains "$d/out2" "SKIP" || return
  assert_contains "$d/err2" "status: 77" || return
}

# Like run_unit, plus finish_run (summary line) and TAP/JUnit reports
# written to $CASE_DIR/r.tap and $CASE_DIR/r.xml.
run_unit_reports() {
  local out_file="$1"
  local err_file="$2"
  shift 2
  local kt
  kt="$(mktemp -d "$CASE_ROOT/run.XXXXXX")"

  set +e
  (
    set -euo pipefail
    TAP_FILE="$CASE_DIR/r.tap"
    JUNIT_FILE="$CASE_DIR/r.xml"
    VERBOSE=1
    init_run "$kt"
    put_self_on_path "$KO_UNDER_TEST"
    run_paths "$@"
    finish_run
    [[ "$had_test_error" -eq 0 ]]
  ) >"$out_file" 2>"$err_file" </dev/null
  KO_RC=$?
  set -e
}

# Mixed fixture in dir $1 (created): pass, fail (with XML special chars), skip, a "#" in a
# name, and a worker suite whose setup fails (suite error, 2 tests not run).
write_mixed_results() {
  mkdir -p "$1"
  printf 'echo "# passes"\n' >"$1/a-pass.sh"
  printf '%s\n' 'echo "out <&\"> x"; echo "err <&\"> y" >&2; exit 3' >"$1/b-fail.sh"
  printf 'echo "# skips"; exit 77\n' >"$1/c-skip.sh"
  printf 'exit 0\n' >"$1/d-hash#name.sh"
  write_fn_suite "$1/e.worker.suite.sh" <<'BODY'
t_one() { :; }
t_two() { :; }
[[ -z "${KNOCKOUT_WORKER:-}" ]] || exit 4
BODY
}

t_unit_summary_line() {
  echo "# summary line counts passed, failed, skipped, not run and suite errors"
  local d
  case_dir summary; d="$CASE_DIR"
  write_mixed_results "$d/t"

  run_unit_reports "$d/out" "$d/err" "$d/t"
  assert_eq "1" "$KO_RC" "mixed results should fail the run" || return
  assert_line_count_regex "$d/out" \
    '^6 tests: 2 passed, 1 failed, 1 skipped, 2 not run, 1 suite errors  [0-9]+\.[0-9]{3}s$' 1 || return
  assert_eq "6 tests:" "$(tail -n 1 "$d/out" | cut -d' ' -f1-2)" "summary should be the last stdout line" || return
  assert_contains "$d/err" "Hint: you can rerun a single test with: knockout.sh run $d/t/b-fail.sh" || return
  assert_line_count_regex "$d/err" '^Hint: ' 1 || return
  assert_eq "Hint:" "$(tail -n 1 "$d/err" | cut -d' ' -f1)" "the hint should be the last stderr line" || return
}

t_unit_rerun_hint() {
  echo "# one rerun hint for the first failed test: its designation, pasteable into knockout.sh run"
  local d
  case_dir rerun-hint; d="$CASE_DIR"
  write_fn_suite "$d/s.suite.sh" <<'BODY'
t_x() { echo "# x $*"; [[ "$1" == ok ]]; }
d_x() { printf '%s\n' $'ok\t0' $'a b\t1' $'a b\t2'; }
BODY
  printf 'exit 0\n' >"$d/pass.sh"

  run_unit_reports "$d/out" "$d/err" "$d/s.suite.sh"
  assert_eq "1" "$KO_RC" "failures should fail the run" || return
  assert_line_count_regex "$d/err" '^Hint: ' 1 || return
  assert_contains "$d/err" "Hint: you can rerun a single test with: knockout.sh run '$d/s.suite.sh::x::a b::1'" || return

  # The hint's designation, unquoted by a shell, selects exactly that case.
  eval "run_unit \"\$d/sel.out\" \"\$d/sel.err\" '$d/s.suite.sh::x::a b::1'"
  assert_contains "$d/sel.out" "1/1 '$d/s.suite.sh::x::a b::1'  " || return

  run_unit_reports "$d/ok.out" "$d/ok.err" "$d/pass.sh"
  assert_eq "0" "$KO_RC" || return
  assert_not_contains "$d/ok.err" "Hint:" || return
}

t_unit_shell_word() {
  echo "# shell_word: as is, single quotes when needed, %q for control characters"
  local w s
  for s in abc 'a b' "it's x" $'a\tb' '' 'x::y z'; do
    shell_word "$s" w
    eval "local back=$w"
    assert_eq "$s" "$back" "shell_word should round-trip: $w" || return
  done
  shell_word abc w; assert_eq "abc" "$w" || return
  shell_word 'a b' w; assert_eq "'a b'" "$w" || return
  shell_word "it's x" w; assert_eq "'it'\\''s x'" "$w" || return
  shell_word $'a\tb' w; assert_eq "\$'a\\tb'" "$w" || return
  shell_word '' w; assert_eq "''" "$w" || return
}

t_unit_report_names_unquoted() {
  echo "# TAP and JUnit name cases by the unquoted designation; the terminal quotes it"
  local d s
  case_dir report-names; d="$CASE_DIR"
  write_fn_suite "$d/s.suite.sh" <<'BODY'
t_x() { echo "# x"; [[ "$1" != fail ]]; }
d_x() { printf '%s\n' $'knock out\tK#1' 'a\\b x' $'fail\tsp ace'; }
BODY
  s="$d/s.suite.sh"
  run_unit_reports "$d/out" "$d/err" "$s"
  assert_eq "1" "$KO_RC" || return
  assert_contains "$d/r.tap" "ok 1 - $s::x::knock out::K\\#1" || return
  assert_contains "$d/r.tap" "ok 2 - $s::x::a\\\\b::x" || return
  assert_contains "$d/r.tap" "not ok 3 - $s::x::fail::sp ace" || return
  assert_contains "$d/r.xml" "classname=\"$s\" name=\"x::knock out::K#1\"" || return
  assert_contains "$d/out" "1/3 '$s::x::knock out::K#1'  " || return
  assert_contains "$d/out" "2/3 '$s::x::a\\b::x'  " || return
  assert_contains "$d/err" "test: '$s::x::fail::sp ace'" || return
  assert_contains "$d/err" "Hint: you can rerun a single test with: knockout.sh run '$s::x::fail::sp ace'" || return
}

t_unit_tap_report() {
  echo "# -t writes a TAP report"
  local d
  case_dir tap; d="$CASE_DIR"
  write_mixed_results "$d/t"

  run_unit_reports "$d/out" "$d/err" "$d/t"
  assert_eq "TAP version 13" "$(head -n 1 "$d/r.tap")" "TAP header" || return
  assert_eq "1..7" "$(tail -n 1 "$d/r.tap")" "TAP plan line at the end" || return
  # Files of a dir run in directory order: match entries, not their numbers.
  assert_line_count_regex "$d/r.tap" "^ok [0-9] - $d/t/a-pass\\.sh\$" 1 || return
  assert_line_count_regex "$d/r.tap" "^not ok [0-9] - $d/t/b-fail\\.sh\$" 1 || return
  assert_line_count_regex "$d/r.tap" "^ok [0-9] - $d/t/c-skip\\.sh # SKIP\$" 1 || return
  assert_line_count_regex "$d/r.tap" "^ok [0-9] - $d/t/d-hash\\\\#name\\.sh\$" 1 || return
  assert_line_count_regex "$d/r.tap" "^not ok [0-9] - $d/t/e\\.worker\\.suite\\.sh\$" 1 || return
  assert_line_count_regex "$d/r.tap" "^not ok [0-9] - $d/t/e\\.worker\\.suite\\.sh::two\$" 1 || return
  assert_line_count_regex "$d/r.tap" '^# notrun, status 4$' 2 || return
  assert_line_count_regex "$d/r.tap" '^(not )?ok [1-7] - ' 7 || return
}

t_unit_junit_report() {
  echo "# --junit-report writes a valid JUnit XML report"
  local d
  case_dir junit; d="$CASE_DIR"
  write_mixed_results "$d/t"

  run_unit_reports "$d/out" "$d/err" "$d/t"
  python3 -c 'import sys, xml.dom.minidom; xml.dom.minidom.parse(sys.argv[1])' "$d/r.xml" \
    || { fail_msg "invalid XML: $d/r.xml"; return 1; }
  assert_contains "$d/r.xml" '<testsuite name="knockout.sh" tests="7" failures="1" errors="3" skipped="1" time="' || return
  assert_contains "$d/r.xml" "<testcase classname=\"$d/t/a-pass.sh\" name=\"$d/t/a-pass.sh\" time=\"" || return
  assert_contains "$d/r.xml" '<failure message="exit status 3">err &lt;&amp;&quot;&gt; y' || return
  assert_contains "$d/r.xml" '<system-out>out &lt;&amp;&quot;&gt; x' || return
  assert_contains "$d/r.xml" '<skipped/>' || return
  assert_contains "$d/r.xml" "<testcase classname=\"$d/t/e.worker.suite.sh\" name=\"two\"" || return
  assert_contains "$d/r.xml" '<error message="notrun, status 4"/>' || return
}

t_unit_report_options() {
  echo "# --tap-report/--junit-report take a file (also --opt=file); --keep-tmp; -v counts; -d, -j, -t, -s are not options; a missing value is an error"
  local got rc args
  got="$(parse_options --tap-report r.tap -k --junit-report r.xml run t 2>&1
    printf '%s|%s|%s|%s' "$TAP_FILE" "$JUNIT_FILE" "$KEEP_TMP" "$OPT_SHIFT")"
  assert_eq "r.tap|r.xml|1|5" "$got" "report files, -k and consumed argument count" || return
  got="$(parse_options --tap-report=a.tap --keep-tmp --junit-report=b.xml -v x 2>&1
    printf '%s|%s|%s|%s|%s' "$TAP_FILE" "$JUNIT_FILE" "$KEEP_TMP" "$VERBOSE" "$OPT_SHIFT")"
  assert_eq "a.tap|b.xml|1|1|4" "$got" "--option=value, --keep-tmp and -v" || return
  got="$(parse_options -vv --verbose -kv x 2>&1; printf '%s|%s' "$VERBOSE" "$OPT_SHIFT")"
  assert_eq "4|3" "$got" "-v and --verbose add up to the verbosity level" || return
  for args in "-d x" "-j x" "-t x" "--junit-report" "--tap-report -k" "--junit-report= x" "--tap-report=" "-k--junit-report x" "--keep" "-h" "--help" "-V" "-s" "--single-test-progress"; do
    rc=0
    # shellcheck disable=SC2086
    ( parse_options $args ) >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" "parse_options $args should be a usage error (exit 2)" || return
  done
}

t_unit_junit_location_fn_suite() {
  echo "# JUnit has file and line of the t_* definition (forked and turbo alike)"
  local d f here line
  case_dir junit-loc; d="$CASE_DIR"
  for f in "$d/a.suite.sh" "$d/a.turbo.suite.sh"; do
    write_fn_suite "$f" <<'BODY'
t_pass() { echo "# pass"; }
t_fail() {
  return 1
}
BODY
  done
  # write_fn_suite: two header lines, the handler, then the body.
  line=$(( 2 + $(print_fn_suite | wc -l) + 2 ))

  here="$PWD"
  cd "$d"
  run_unit_reports "$d/out" "$d/err" a.suite.sh a.turbo.suite.sh
  cd "$here"
  assert_eq "1" "$KO_RC" "failing tests should fail the run" || return
  for f in a.suite.sh a.turbo.suite.sh; do
    assert_line_count_regex "$d/r.xml" \
      "<testcase classname=\"${f//./\\.}\" name=\"fail\" time=\"[0-9.]+\" file=\"${f//./\\.}\" line=\"$line\">" 1 || return
    assert_line_count_regex "$d/r.xml" \
      "<testcase classname=\"${f//./\\.}\" name=\"pass\" time=\"[0-9.]+\" file=\"${f//./\\.}\" line=\"$((line - 1))\">" 1 || return
  done
}

t_unit_junit_location_python() {
  echo "# JUnit has the failing line of a python3-unittest test, relative to the cwd"
  local d here
  case_dir junit-loc-py; d="$CASE_DIR"
  mkdir -p "$d/proj/tests" "$d/proj/knockout-tests"
  : >"$d/proj/tests/__init__.py"
  cat >"$d/proj/tests/test_loc.py" <<'PYTEST'
import unittest


def check(x):
    assert x == 2


class LocTest(unittest.TestCase):
    def test_direct(self):
        self.assertEqual(1, 2)

    def test_helper(self):
        check(1)

    def test_pass(self):
        pass
PYTEST
  printf '%s\n' 'cd "$(dirname "$0")/.." && exec knockout.sh python3-unittest discover -s tests -t . "$@"' \
    >"$d/proj/knockout-tests/u.worker.suite.sh"

  here="$PWD"
  cd "$d"
  run_unit_reports "$d/out" "$d/err" proj/knockout-tests
  cd "$here"
  assert_eq "1" "$KO_RC" "failing unittest should fail the run" || return
  local tc='<testcase classname="proj/knockout-tests/u\.worker\.suite\.sh" name="tests\.test_loc\.LocTest\.'
  assert_line_count_regex "$d/r.xml" "${tc}test_direct\" time=\"[0-9.]+\" file=\"proj/tests/test_loc\.py\" line=\"10\">" 1 || return
  assert_line_count_regex "$d/r.xml" "${tc}test_helper\" time=\"[0-9.]+\" file=\"proj/tests/test_loc\.py\" line=\"5\">" 1 || return
  assert_line_count_regex "$d/r.xml" "${tc}test_pass\" time=\"[0-9.]+\">" 1 || return
}

t_unit_worker_loc_file_overrides() {
  echo "# a worker's PREFIX.loc overrides the listing location; workers get no #@ lines"
  local d
  case_dir worker-loc; d="$CASE_DIR"
  write_fn_suite "$d/w.worker.suite.sh" <<'BODY'
if [[ "${KNOCKOUT_WORKER:-}" == 1 ]]; then
  echo "#!worker"
  while IFS= read -r line; do
    printf '%s\n' "$line" >>"$(dirname "$0")/seen"
    idx="${line%%$'\t'*}" rest="${line#*$'\t'}"
    prefix="${rest%%$'\t'*}"
    : >"$prefix.out"; : >"$prefix.err"; echo 0 >"$prefix.status"
    [[ "${rest#*$'\t'}" != two ]] || printf 'own file.txt\t42\n' >"$prefix.loc"
    echo "$idx 0.001"
  done
  exit 0
fi
if (( $# == 0 )); then printf '#!testsuite\n#@ listed.txt:7\none\n#@ x.txt:8\ntwo\n#@ a:b.txt:9\nthree\nfour\n'; exit 88; fi
BODY

  run_unit_reports "$d/out" "$d/err" "$d/w.worker.suite.sh"
  assert_eq "0" "$KO_RC" "worker run should pass" || return
  assert_contains "$d/out" "4/4" || return
  assert_eq $'one\ntwo\nthree\nfour' "$(cut -f3- "$d/seen")" "worker should get test lines only" || return
  assert_line_count_regex "$d/r.xml" 'name="one" time="[0-9.]+" file="listed\.txt" line="7">' 1 || return
  assert_line_count_regex "$d/r.xml" 'name="two" time="[0-9.]+" file="own file\.txt" line="42">' 1 || return
  assert_line_count_regex "$d/r.xml" 'name="three" time="[0-9.]+" file="a:b\.txt" line="9">' 1 || return
  assert_line_count_regex "$d/r.xml" 'name="four" time="[0-9.]+">' 1 || return
}

t_unit_suite_cases_get_empty_stdin() {
  echo "# suite cases get empty stdin (forked and turbo)"
  local d f
  case_dir suite-stdin; d="$CASE_DIR"
  for f in "$d/a.suite.sh" "$d/a.turbo.suite.sh"; do
    write_fn_suite "$f" <<'BODY'
t_one() { echo "# one"; [[ -z "$(cat)" ]] || { echo "stdin not empty" >&2; return 1; }; }
t_two() { echo "# two"; [[ -z "$(cat)" ]] || { echo "stdin not empty" >&2; return 1; }; }
BODY
  done

  run_unit "$d/out" "$d/err" "$d/a.suite.sh" "$d/a.turbo.suite.sh"
  assert_eq "0" "$KO_RC" "suite cases should read empty stdin" || return
  assert_file_empty "$d/err" || return
  assert_contains "$d/out" "4/4" || return
}

t_int_commands() {
  echo "# knockout.sh equals knockout.sh run; a file argument is an unknown command; run takes paths; options also after paths, -- ends them; --help; discover is explicit; python3-unittest usage"
  local d here
  case_dir commands; d="$CASE_DIR"
  mkdir -p "$d/proj/knockout-tests"
  printf 'echo "# a"\n' >"$d/proj/knockout-tests/a.sh"

  here="$PWD"
  cd "$d/proj"
  run_ko "$d/bare.out" "$d/bare.err"
  local bare_rc="$KO_RC"
  run_ko "$d/run.out" "$d/run.err" run
  local run_rc="$KO_RC"
  run_ko "$d/file.out" "$d/file.err" knockout-tests/a.sh
  local file_rc="$KO_RC"
  run_ko "$d/missing.out" "$d/missing.err" run nope
  local missing_rc="$KO_RC"
  run_ko "$d/onefile.out" "$d/onefile.err" run -v knockout-tests/a.sh
  local onefile_rc="$KO_RC"
  run_ko "$d/discpath.out" "$d/discpath.err" discover knockout-tests
  local discpath_rc="$KO_RC"
  run_ko "$d/after.out" "$d/after.err" run knockout-tests -v
  local after_rc="$KO_RC"
  run_ko "$d/aftertap.out" "$d/aftertap.err" run knockout-tests --tap-report "$d/after.tap"
  local aftertap_rc="$KO_RC"
  run_ko "$d/afterbad.out" "$d/afterbad.err" run knockout-tests -x
  local afterbad_rc="$KO_RC"
  printf 'echo "# dash"\n' >"$d/proj/-dash.sh"
  run_ko "$d/dash.out" "$d/dash.err" run -v -- -dash.sh
  local dash_rc="$KO_RC"
  printf '#!/bin/sh\necho "# exe"\n' >"$d/proj/exe.sh"
  chmod +x "$d/proj/exe.sh"
  run_ko "$d/exe.out" "$d/exe.err" run -v exe.sh
  local exe_rc="$KO_RC"
  run_ko "$d/help.out" "$d/help.err" --help
  local help_rc="$KO_RC"
  run_ko "$d/py1.out" "$d/py1.err" python3-unittest
  local py1_rc="$KO_RC"
  run_ko "$d/py2.out" "$d/py2.err" python3-unittest discover -x y
  local py2_rc="$KO_RC"
  cd "$here"
  mkdir -p "$d/empty"
  cd "$d/empty"
  run_ko "$d/nodirs.out" "$d/nodirs.err" discover
  local nodirs_rc="$KO_RC"
  cd "$here"

  assert_eq "0 0" "$bare_rc $run_rc" "knockout.sh and knockout.sh run should pass" || return
  assert_eq "$(normalize_run "$d/bare.out")" "$(normalize_run "$d/run.out")" "knockout.sh and knockout.sh run should match" || return
  assert_eq "2" "$file_rc" "file argument should be a usage error" || return
  assert_eq 'knockout.sh: unknown command: knockout-tests/a.sh; did you mean: knockout.sh run knockout-tests/a.sh (see knockout.sh --help)' \
    "$(<"$d/file.err")" "one line with a suggestion, no usage" || return
  assert_eq "0" "$after_rc" "option after a path should work" || return
  assert_contains "$d/after.out" "1/1 knockout-tests/a.sh  " || return
  assert_eq "0" "$aftertap_rc" "option with a value after a path should work" || return
  assert_contains "$d/after.tap" "1..1" || return
  assert_eq "2" "$afterbad_rc" "unknown option after a path should be a usage error" || return
  assert_eq 'knockout.sh: unknown option: -x (see knockout.sh --help)' "$(<"$d/afterbad.err")" "unknown option after paths" || return
  assert_eq "0" "$dash_rc" "a path after -- may begin with -" || return
  assert_contains "$d/dash.out" "1/1 -dash.sh  " || return
  assert_eq "0" "$exe_rc" "an executable named without a / runs from the cwd, not PATH" || return
  assert_contains "$d/exe.out" "1/1 exe.sh  " || return
  assert_eq "0" "$help_rc" "--help should succeed" || return
  assert_contains "$d/help.out" "usage: ${KO_UNDER_TEST##*/} [run] [OPTIONS] [PATH...]" || return
  assert_file_empty "$d/help.err" || return
  assert_eq "2" "$missing_rc" "missing run path should exit 2" || return
  assert_contains "$d/missing.err" "die: path not found: nope" || return
  assert_eq "0" "$onefile_rc" "run with a test file should pass" || return
  assert_contains "$d/onefile.out" "1/1 knockout-tests/a.sh" || return
  assert_eq "2" "$discpath_rc" "discover with a path should be a usage error" || return
  assert_eq "2" "$nodirs_rc" "discover without test dirs should be a usage error" || return
  assert_eq "knockout.sh: no test dirs found (knockout-tests/ or .knockout-tests) below $d/empty (see knockout.sh --help)" \
    "$(<"$d/nodirs.err")" "one line, no usage" || return
  assert_contains "$d/discpath.err" "discover takes no path: knockout-tests" || return
  assert_eq "1 1" "$py1_rc $py2_rc" "python3-unittest without discover or with unknown option should fail" || return
  assert_contains "$d/py1.err" "usage: knockout.sh python3-unittest discover" || return
  assert_contains "$d/py2.err" "usage: knockout.sh python3-unittest discover" || return
}

# --- unit tests of single functions ---

t_unit_name_classification() {
  echo "# is_suite / is_turbo / is_sh classify file names"
  local f
  for f in a.suite a.suite.sh a.suite.py dir/a.turbo.suite.sh; do
    is_suite "$f" || { fail_msg "should be a suite: $f"; return 1; }
  done
  for f in .suite suite.sh a.suites a_suite.sh a.sh; do
    ! is_suite "$f" || { fail_msg "should not be a suite: $f"; return 1; }
  done
  is_turbo a.turbo.suite.sh || { fail_msg "a.turbo.suite.sh should be turbo"; return 1; }
  ! is_turbo a.suite.sh || { fail_msg "a.suite.sh should not be turbo"; return 1; }
  ! is_turbo a.turbo.suite || { fail_msg "turbo needs .sh"; return 1; }
  is_sh x.sh && ! is_sh x.bash || { fail_msg "is_sh wrong"; return 1; }
}

t_unit_sanitize_name() {
  echo "# sanitize_name maps designations to safe file names"
  local v
  sanitize_name "dir/a.suite.sh::case (x y)" v
  assert_eq "dir__a.suite.sh__case__x_y_" "$v" || return
  assert_eq "a_b" "$(sanitize_name "a b")" "printing form" || return
}

t_unit_parse_suite_line() {
  echo "# parse_suite_line splits on TABs, else parses bash words"
  parse_suite_line $'tabbed\tthree words\tfour'
  assert_eq "3|tabbed|three words|four" "${#PARSED_ARGS[@]}|${PARSED_ARGS[0]}|${PARSED_ARGS[1]}|${PARSED_ARGS[2]}" || return
  parse_suite_line $'alpha "two words" \'single\' x'
  assert_eq "4|alpha|two words|single|x" "${#PARSED_ARGS[@]}|${PARSED_ARGS[0]}|${PARSED_ARGS[1]}|${PARSED_ARGS[2]}|${PARSED_ARGS[3]}" || return
}

t_unit_parse_suite_line_tab_fields() {
  echo "# a TAB line gives one argument per field, verbatim: empty fields stay, nothing is globbed"
  local d j line expected
  case_dir parse-tabs; d="$CASE_DIR"
  touch "$d/a-file"
  cd "$d"
  for line in $'x\t\ty|3:x||y|' $'x\t|2:x||' $'\tx|2:|x|' $'\t\t|3:|||' $'x\t*|2:x|*|' $'x\t?-file|2:x|?-file|' \
      $'x\ta b|2:x|a b|'; do
    expected="${line#*|}"
    parse_suite_line "${line%%|*}"
    printf -v j '%s|' "${PARSED_ARGS[@]}"
    assert_eq "$expected" "${#PARSED_ARGS[@]}:$j" "fields of $(printf '%q' "${line%%|*}")" || return
  done
}

t_unit_case_designation() {
  echo "# suite_case_designation joins name and args with ::, unquoted"
  suite_case_designation s.suite.sh
  assert_eq "s.suite.sh" "$CASE_DESIGNATION" || return
  suite_case_designation s.suite.sh add
  assert_eq "s.suite.sh::add" "$CASE_DESIGNATION" || return
  suite_case_designation s.suite.sh add "1 2" 3
  assert_eq "s.suite.sh::add::1 2::3" "$CASE_DESIGNATION" || return
}

t_unit_description_and_progress() {
  echo "# description extraction and progress line format"
  local d desc
  case_dir progress; d="$CASE_DIR"
  printf '# hello world\nmore\n' >"$d/with"
  printf 'no description\n' >"$d/without"
  printf '# no newline' >"$d/nonl"
  extract_description_from_stdout "$d/with" desc
  assert_eq "hello world" "$desc" || return
  extract_description_from_stdout "$d/without" desc
  assert_eq "" "$desc" || return
  extract_description_from_stdout "$d/nonl" desc
  assert_eq "no newline" "$desc" || return
  assert_eq "2/10 f::x  0.012s  -- hi" "$(VERBOSE=1; print_progress S 2 10 f::x 0.012 hi)" || return
  assert_eq "1/1 f  0.000s  SKIP" "$(VERBOSE=1; print_progress T 1 1 f 0.000 "" SKIP)" || return
  assert_eq "" "$(VERBOSE=1; print_progress L 1 1 f 0.000 "")" "phase L prints no progress" || return
  assert_eq "" "$(VERBOSE=0; print_progress S 1 1 f 0.000 "")" "compact mode prints no per-test line" || return
}

t_unit_testsuite_output_helpers() {
  echo "# testsuite marker detection, line extraction and counting"
  local d
  case_dir suite-helpers; d="$CASE_DIR"
  printf '#!testsuite\n# heading\none\n\ntwo x\n' >"$d/out"
  is_testsuite_output "$d/out" || { fail_msg "marker not detected"; return 1; }
  printf 'x\n#!testsuite\n' >"$d/nomark"
  ! is_testsuite_output "$d/nomark" || { fail_msg "marker must be first line"; return 1; }
  write_testsuite_lines "$d/out" "$d/lines"
  assert_eq $'one\n\ntwo x' "$(<"$d/lines")" || return
  assert_eq "2" "$(count_suite_lines "$d/lines")" || return
  : >"$d/empty"
  assert_eq "0" "$(count_suite_lines "$d/empty")" || return
}

t_unit_report_error() {
  echo "# report_error prints status, hint and both streams"
  local d
  case_dir report; d="$CASE_DIR"
  printf 'out no newline' >"$d/out"
  : >"$d/err"
  report_error "x.sh" 3 "$d/out" "$d/err" "some hint" 2>"$d/report"
  assert_eq "1" "$had_test_error" "report_error should flag the run" || return
  assert_eq $'ERROR\ntest: x.sh\nstatus: 3\nhint: some hint\n--- stdout ---\nout no newline\n--- stderr ---\n(empty)' "$(<"$d/report")" || return
}

t_unit_discover_test_dirs() {
  echo "# discover_test_dirs finds named and marked dirs, skips hidden"
  local d
  case_dir discover; d="$CASE_DIR"
  mkdir -p "$d/b/knockout-tests" "$d/a" "$d/.hidden/knockout-tests" "$d/c/.git" "$d/plain"
  : >"$d/a/.knockout-tests"
  : >"$d/c/.git/.knockout-tests"
  assert_eq $'a\nb/knockout-tests' "$(cd "$d" && discover_test_dirs)" || return
}

t_unit_cwd_test_dirs() {
  echo "# run without PATH takes knockout-tests/ in cwd and cwd itself if marked, nothing nested"
  local d
  case_dir cwd-dirs; d="$CASE_DIR"
  mkdir -p "$d/named/knockout-tests" "$d/marked" "$d/both/knockout-tests" "$d/nested/sub/knockout-tests"
  : >"$d/marked/.knockout-tests"
  : >"$d/both/.knockout-tests"
  : >"$d/nested/sub/.knockout-tests"
  assert_eq "knockout-tests" "$(cd "$d/named" && cwd_test_dirs && printf '%s' "${RUN_ARGS[*]}")" "named" || return
  assert_eq "." "$(cd "$d/marked" && cwd_test_dirs && printf '%s' "${RUN_ARGS[*]}")" "marked" || return
  assert_eq ". knockout-tests" "$(cd "$d/both" && cwd_test_dirs && printf '%s' "${RUN_ARGS[*]}")" "both" || return
  assert_eq "1" "$(cd "$d/nested" && if cwd_test_dirs; then echo 0; else echo 1; fi)" "nested only returns 1" || return
}

t_unit_fn_suite_handler() {
  echo "# fn-suite handler lists, skips --options, rejects unknown tests"
  local d
  case_dir handler; d="$CASE_DIR"
  {
    print_fn_suite
    printf 't_b() { echo "b:$*"; }\nt_a() { :; }\ntestsuite_main "$@"\n'
  } >"$d/s.sh"
  local rc=0 n
  n="$(print_fn_suite | wc -l)"
  bash "$d/s.sh" >"$d/list" || rc=$?
  assert_eq "88" "$rc" "listing exits 88" || return
  assert_eq "#!testsuite"$'\n'"#@ $d/s.sh:$((n + 2))"$'\na\n'"#@ $d/s.sh:$((n + 1))"$'\nb' \
    "$(<"$d/list")" "listing has a location line before each test" || return
  assert_eq "b:x y" "$(bash "$d/s.sh" --opt -- b x y)" || return
  rc=0
  bash "$d/s.sh" nope 2>"$d/err" || rc=$?
  assert_eq "1" "$rc" "unknown test exits 1" || return
  assert_contains "$d/err" "no such test: nope" || return
}

t_int_sourcing_runs_nothing() {
  echo "# sourcing knockout defines functions only"
  local d
  case_dir sourcing; d="$CASE_DIR"
  bash -c 'source "$1" fn-suite; declare -F run_paths >/dev/null || exit 3; trap -p EXIT' _ "$KO_UNDER_TEST" >"$d/out" 2>"$d/err" \
    || { fail_msg "sourcing failed or run_paths missing"; return 1; }
  assert_file_empty "$d/out" || return
  assert_file_empty "$d/err" || return
}

t_unit_elapsed_secs() {
  echo "# elapsed_secs computes seconds from EPOCHREALTIME values"
  local v
  elapsed_secs 100.000000 100.000000 v; assert_eq "0.000" "$v" "zero" || return
  elapsed_secs 100.000000 101.000000 v; assert_eq "1.000" "$v" "whole second" || return
  elapsed_secs 100.000000 100.012999 v; assert_eq "0.012" "$v" "truncates to ms" || return
  elapsed_secs 100.999500 101.000400 v; assert_eq "0.000" "$v" "carry across decimal point" || return
  elapsed_secs 100.900000 102.150000 v; assert_eq "1.250" "$v" "seconds and ms" || return
  elapsed_secs 100,000000 100,250000 v; assert_eq "0.250" "$v" "comma decimal separator" || return
}

t_unit_elapsed_time_is_plausible() {
  echo "# reported times match a 0.1s sleep (forked and turbo)"
  local d t
  case_dir plausible-time; d="$CASE_DIR"
  printf 'sleep 0.1\n' >"$d/slow.sh"
  write_fn_suite "$d/slow.turbo.suite.sh" <<'BODY'
t_nap() { sleep 0.1; }
BODY

  run_unit "$d/out" "$d/err" "$d/slow.sh" "$d/slow.turbo.suite.sh"
  assert_eq "0" "$KO_RC" "slow tests should pass" || return
  for t in "$d/slow.sh" "$d/slow.turbo.suite.sh::nap"; do
    local secs
    secs="$(sed -nE "s#^[0-9]+/[0-9]+ ${t//./\\.}  ([0-9]+\.[0-9]{3})s.*#\1#p" "$d/out")"
    [[ -n "$secs" ]] || { fail_msg "no progress line for $t"; sed 's/^/      | /' "$d/out" >&2; return 1; }
    # 0.100 <= secs < 0.300, compared in ms
    local ms=$(( 10#${secs/./} ))
    (( ms >= 100 && ms < 300 )) || { fail_msg "implausible time for $t: ${secs}s"; return 1; }
  done
}

testsuite_main "$@"
