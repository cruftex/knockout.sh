# TODO

- [ ] improve scripts/release.sh
  - Add another step with a codex call to create a summary since last release
  - scripts/release.sh should also publish the draft (today: publish by hand on GitHub)
- [ ] Implement Fail Fast semantics, parameter: --stop-on-error and env var KNOCKOUT_STOP_ON_ERROR=true
- [ ] Assertions: Scan popular public projects with shell tests suites and propose a generic useful assertion library in docs/design/assertions-draft.md
- [ ] Assertions: A failure cannot be pinned down to a line number. However, a failing assertion could print the line number. Define standard err pattern for a failure location.
- [ ] When executing all tests in a directory an editor backup file like, xy~, might be executed as test or fail, do
  some research what file patterns should be ignored on directory scanning and implement a filter
- [ ] `TMPDIR` leaks into tests depending on the caller's environment: `init_run` in `bin/knockout.sh`
  stores knockout.sh's own temp dir in `TMPDIR`. If `TMPDIR` was already exported, tests inherit it,
  so their `mktemp` files land there and are removed with it (or kept with `-k`). If it wasn't,
  tests use `/tmp`. Fix: use an internal variable (e.g. `KO_TMP`), or export `TMPDIR` on purpose
  and document it. Either way, add a test and update the canonical prompt ("Single temporary
  directory for all outputs").
- [ ] Files of a test directory run in `find` order, not sorted: `collect_files_or_die` in
  `bin/knockout.sh` uses `find -maxdepth 1` without sorting, so run and report order can differ
  between machines and file systems. Project mode sorts the directories, but not their files.
  Sort them (`LC_ALL=C`), add a test, and say so in the canonical prompt.
- [ ] Parallel runs: `-j N` / `--jobs N` is reserved for the number of parallel jobs (as in make, bats,
  ShellSpec). Measure first (see "Parallel runs" in docs/gap-analysis.md); it changes the ordered
  progress output.
- [ ] `discover` leaks `find` errors for unreadable directories: `discover_test_dirs` in
  `bin/knockout.sh` lets `find` write `Permission denied` to stderr (seen when run in `/tmp`).
  Decide: skip unreadable dirs silently, or report them as one clear line; add a test.
- [ ] `-vv` (formerly `-v`) also passes the phase L listing output through (`#!testsuite`, `#@`
  lines, test names). Probably only the output of the cases should be passed through.
- [ ] README progress sample shows `examples/example.suite.sh::later` (SKIP), but no `t_later`
  exists in the examples. Update the sample or add the test.
- [ ] `examples/example.turbo.suite.sh` is a byte-for-byte copy of `examples/example.suite.sh`
  (its header even says the same); make it show something turbo-specific or drop it.
