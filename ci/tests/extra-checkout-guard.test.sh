#!/usr/bin/env bash
# Regression cases for extra-checkout-guard.sh. Run: bash ci/tests/extra-checkout-guard.test.sh
set -uo pipefail

guard="$(cd "$(dirname "$0")" && pwd)/extra-checkout-guard.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

ws=$tmp/ws
outside=$tmp/outside
mkdir -p "$ws/src" "$ws/node_modules/pkg" "$ws/.git" "$ws/sub/inner" "$outside/extra"
touch "$ws/package.json" "$ws/src/index.ts" "$outside/keep"
ln -s "$outside" "$ws/linked"
ln -s "$ws/sub" "$ws/inlink"
ln -s "$tmp/missing" "$ws/dangling"
mkdir -p "$ws/real" && ln -s "$outside" "$ws/real/out"

pass=0
failed=0
check() { # check <expect ok|fail> <repo> <path>
  local expect=$1 repo=$2 dir=$3 out rc
  out=$(GITHUB_WORKSPACE=$ws bash "$guard" "$repo" "$dir" 2>&1)
  rc=$?
  if { [[ $expect == ok ]] && ((rc == 0)); } || { [[ $expect == fail ]] && ((rc != 0)); }; then
    pass=$((pass + 1))
  else
    failed=$((failed + 1))
    echo "FAIL: expected $expect for repo='$repo' path='$dir' (rc=$rc): $out"
  fi
}

R=OsomePteLtd/pablo
# accepted: new directories reached through real directories
check ok "$R" .extra-checkout
check ok "$R" vendor/pablo
check ok "$R" sub/new
check ok "$R" sub/inner/new
check ok "$R" pablo-schema_1
# existing caller content would be cleared by actions/checkout
check fail "$R" src
check fail "$R" node_modules
check fail "$R" node_modules/new
check fail "$R" .git
check fail "$R" .git/new
check fail "$R" sub
check fail "$R" sub/inner
check fail "$R" package.json
check fail "$R" package.json/new
# symlinks in any component, pointing outside or inside the workspace, or dangling
check fail "$R" linked
check fail "$R" linked/extra
check fail "$R" linked/new
check fail "$R" inlink/new
check fail "$R" real/out/new
check fail "$R" dangling
check fail "$R" dangling/new
# traversal and malformed paths
check fail "$R" ""
check fail "$R" .
check fail "$R" ./x
check fail "$R" ..
check fail "$R" ../up
check fail "$R" a/../b
check fail "$R" a/./b
check fail "$R" a//b
check fail "$R" a/
check fail "$R" /abs
check fail "$R" -rf
check fail "$R" 'a b'
# shellcheck disable=SC2016 # literal, must not expand
check fail "$R" '$(touch x)'
# repo format
check fail "" .extra-checkout
check fail OsomePteLtd .extra-checkout
check fail OsomePteLtd/pablo/x .extra-checkout
check fail 'Osome PteLtd/pablo' .extra-checkout
# the guard never writes: outside dir untouched
[[ -f "$outside/keep" && -d "$outside/extra" && ! -e "$outside/new" ]] || { failed=$((failed + 1)); echo "FAIL: outside directory changed"; }

echo "extra-checkout-guard: $pass passed, $failed failed"
((failed == 0))
