#!/usr/bin/env bash
# Guard for the opt-in extra checkout in ci/tests/action.yml, run before actions/checkout writes anything.
# actions/checkout clears an existing destination that is not already a checkout of the requested repo,
# and its containment check (path.resolve) does not follow symlinks. So the destination must be:
#   - a relative path of plain segments (no '.', '..', empty segments, leading '-', or odd characters)
#   - a NEW directory (it must not exist yet), so no caller file, node_modules or .git can be cleared
#   - reached only through real directories inside the canonical workspace (no symlink in any component)
# Usage: extra-checkout-guard.sh <owner/repo> <workspace-relative path>   (uses GITHUB_WORKSPACE)
set -euo pipefail

repo=${1-}
dir=${2-}
ws=${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is not set}

fail() {
  echo "::error::$1"
  exit 1
}

[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "extra_checkout_repo must be owner/repo, got '$repo'"

[[ "$dir" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*$ ]] || fail "extra_checkout_path must be a relative path of [A-Za-z0-9_./-], got '$dir'"
if [[ "$dir" =~ (^|/)\.\.?(/|$) || "$dir" == *//* || "$dir" == */ ]]; then
  fail "extra_checkout_path must not contain '.', '..' or empty segments, got '$dir'"
fi
case "${dir%%/*}" in
  .git | node_modules) fail "extra_checkout_path must not be inside ${dir%%/*}, got '$dir'" ;;
esac

ws_real=$(cd -P -- "$ws" && pwd -P) || fail "cannot resolve GITHUB_WORKSPACE '$ws'"

cur=$ws_real
rest=$dir
while true; do
  seg=${rest%%/*}
  cur=$cur/$seg
  rel=${cur#"$ws_real"/}
  if [[ -L "$cur" ]]; then
    fail "extra_checkout_path component '$rel' is a symlink"
  fi
  if [[ "$rest" != */* ]]; then
    if [[ -e "$cur" ]]; then
      fail "extra_checkout_path '$dir' already exists; use a new directory so checkout cannot clear caller files"
    fi
    break
  fi
  rest=${rest#*/}
  if [[ -e "$cur" ]]; then
    [[ -d "$cur" ]] || fail "extra_checkout_path component '$rel' is not a directory"
    real=$(cd -P -- "$cur" && pwd -P)
    [[ "$real" == "$ws_real"/* ]] || fail "extra_checkout_path component '$rel' resolves outside the workspace"
  fi
done

echo "extra checkout destination ok: $dir"
