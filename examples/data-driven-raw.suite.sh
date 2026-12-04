#!/usr/bin/env bash
# Data-driven testsuite without the fn-suite handler. The listing is a cross
# product of two dimensions (implementation x input row). Lines are TAB-separated,
# so arguments may contain spaces. Each case runs: IMPL INPUT EXPECTED
# Run one case: bash examples/data-driven-raw.suite.sh upper_tr 'knock out' 'KNOCK OUT'
set -euo pipefail

# Code under test: two implementations of the same function.
upper_bash() { echo "${1^^}"; }
upper_tr() { tr a-z A-Z <<<"$1"; }

if (( $# == 0 )); then
  echo '#!testsuite'
  for impl in upper_bash upper_tr; do
    for row in $'knock out\tKNOCK OUT' $'Hello World\tHELLO WORLD' $'a\tA'; do
      printf '%s\t%s\n' "$impl" "$row"
    done
  done
  exit 88
fi

echo "# $1: $2"
got="$("$1" "$2")"
[[ "$got" == "$3" ]] || { echo "expected '$3', got '$got'" >&2; exit 1; }
