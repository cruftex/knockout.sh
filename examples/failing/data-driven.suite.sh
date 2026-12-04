#!/usr/bin/env bash
# A data-driven suite with a bug in one implementation: sum_loop ignores
# negative numbers, so only some cases of that dimension fail.
# The hint before the summary names the first failed case; paste it to rerun it.
set -euo pipefail
source <(knockout.sh fn-suite)

sum_arith() { echo $(( $1 + $2 )); }
sum_loop() {
  local n="$1" i
  for (( i = 0; i < $2; i++ )); do (( ++n )); done   # bug: b < 0 is ignored
  echo "$n"
}

d_sum() {
  for impl in sum_arith sum_loop; do
    for row in "2 3 5" "-3 4 1" "7 -9 -2"; do
      echo "$impl $row"
    done
  done
}

t_sum() {
  echo "# $1 adds $2 and $3"
  got="$("$1" "$2" "$3")"
  [[ "$got" == "$4" ]] || { echo "expected $4, got $got" >&2; return 1; }
}

t_later() {
  echo "# not ready yet: exit 77 skips"
  exit 77
}

testsuite_main "$@"
