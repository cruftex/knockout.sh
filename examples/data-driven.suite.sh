#!/usr/bin/env bash
# Data-driven knockout testsuite: d_sum provides the cases of t_sum, a cross
# product of two dimensions (implementation x table row).
# Run one case: bash examples/data-driven.suite.sh sum sum_awk 2 3 5
set -euo pipefail
source <(knockout.sh fn-suite)

# Code under test: two implementations of the same function.
sum_arith() { echo $(( $1 + $2 )); }
sum_awk() { awk -v a="$1" -v b="$2" 'BEGIN { print a + b }'; }

# Data provider: one line per case, the arguments of t_sum.
d_sum() {
  for impl in sum_arith sum_awk; do
    for row in "0 0 0" "2 3 5" "-3 4 1" "7 -9 -2"; do
      echo "$impl $row"
    done
  done
}

# $1 is the implementation, called with $2 and $3; $4 is the expected sum.
t_sum() {
  echo "# $1 adds $2 and $3"
  got="$("$1" "$2" "$3")"
  [[ "$got" == "$4" ]] || { echo "expected $4, got $got" >&2; return 1; }
}

testsuite_main "$@"
