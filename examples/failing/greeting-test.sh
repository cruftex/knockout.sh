#!/usr/bin/env bash
# A plain test that fails: it says on stderr what went wrong and exits non-zero.
set -euo pipefail

greet() { echo "hallo"; }   # bug: should say hello

echo "# greeting says hello"
got="$(greet)"
[[ "$got" == hello ]] || { echo "expected hello, got: $got" >&2; exit 1; }
