#!/usr/bin/env bash
# Unit tests for packages/e2e-gate-check/action.yml (Select board row & state-check).
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ACTION_YML="$HERE/action.yml"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

extract_step() {
  ruby -ryaml -e '
    doc = YAML.load_file(ARGV[0])
    step = doc.fetch("runs").fetch("steps").find { |s| s["id"] == ARGV[1] }
    abort("step not found: #{ARGV[1]}") unless step
    print step.fetch("run")
  ' "$ACTION_YML" "$1" > "$2"
}

extract_step select-row "$TMP/select-row.sh"
extract_step state-check "$TMP/state-check.sh"

expect() { # name expected actual
  if [ "$2" = "$3" ]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1: expected '$2', got '$3'"
    FAILURES=$((FAILURES + 1))
  fi
}

expect_contains() { # name needle haystack
  if [[ "$3" == *"$2"* ]]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1: expected output to contain '$2', got: $3"
    FAILURES=$((FAILURES + 1))
  fi
}

expect_not_contains() { # name needle haystack
  if [[ "$3" != *"$2"* ]]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1: expected output NOT to contain '$2'"
    FAILURES=$((FAILURES + 1))
  fi
}

run_select() { # board_json service domain_tag anchor_domain_tag
  local run_dir="$TMP/run"
  rm -rf "$run_dir"
  mkdir -p "$run_dir/e2e-gate"
  printf '%s' "$1" > "$run_dir/e2e-gate/board.json"
  : > "$run_dir/summary.md"

  RUNNER_TEMP="$run_dir" GITHUB_STEP_SUMMARY="$run_dir/summary.md" \
    INPUT_EXECUTION_TAG="@e2e" INPUT_SERVICE="$2" \
    INPUT_DOMAIN_TAG="$3" INPUT_ANCHOR_DOMAIN_TAG="$4" \
    E2E_REPO="OsomePteLtd/e2e-testing" ANCHOR_SHA="deadbeef1234" \
    bash "$TMP/select-row.sh" > "$run_dir/stdout.log" 2>&1
  LAST_RC=$?
  LAST_TAG=$(cat "$run_dir/e2e-gate/tag_used.txt" 2>/dev/null || true)
  LAST_KEY=$(cat "$run_dir/e2e-gate/key_used.txt" 2>/dev/null || true)
  LAST_DECISION=$(cat "$run_dir/e2e-gate/gate_decision.txt" 2>/dev/null || true)
  LAST_SUMMARY=$(cat "$run_dir/summary.md")
  LAST_STDOUT=$(cat "$run_dir/stdout.log")
}

run_state() { # row_json tag_used key_used
  local run_dir="$TMP/state"
  rm -rf "$run_dir"
  mkdir -p "$run_dir/e2e-gate"
  printf '%s' "$1" > "$run_dir/e2e-gate/selected_row.json"
  printf '%s' "$2" > "$run_dir/e2e-gate/tag_used.txt"
  printf '%s' "$3" > "$run_dir/e2e-gate/key_used.txt"
  : > "$run_dir/summary.md"

  RUNNER_TEMP="$run_dir" GITHUB_STEP_SUMMARY="$run_dir/summary.md" \
    bash "$TMP/state-check.sh" > "$run_dir/stdout.log" 2>&1
  LAST_RC=$?
  LAST_DECISION=$(cat "$run_dir/e2e-gate/gate_decision.txt" 2>/dev/null || true)
  LAST_SUMMARY=$(cat "$run_dir/summary.md")
  LAST_STDOUT=$(cat "$run_dir/stdout.log")
}

BOARD_FULL='{"@e2e+#billy":{"state":"success"},"@e2e+@billing":{"state":"success"},"@e2e+umbrella":{"state":"success"}}'
BOARD_LEGACY='{"@e2e+@billing":{"state":"success"},"@e2e+umbrella":{"state":"success"}}'
BOARD_ANCHOR='{"@e2e+@payments":{"state":"success"},"@e2e+umbrella":{"state":"success"}}'
BOARD_UMBRELLA='{"@e2e+umbrella":{"state":"success"}}'

run_select "$BOARD_FULL" billy "" ""
expect 'new caller resolves #<service>' '0|#billy|@e2e+#billy' "$LAST_RC|$LAST_TAG|$LAST_KEY"

run_select "$BOARD_FULL" billy "@billing" ""
expect 'legacy scalar caller prefers #<service> when present' '0|#billy|@e2e+#billy' "$LAST_RC|$LAST_TAG|$LAST_KEY"

run_select "$BOARD_LEGACY" billy "@billing" ""
expect 'legacy scalar caller falls back to domain_tag when #<service> missing' '0|@billing|@e2e+@billing' "$LAST_RC|$LAST_TAG|$LAST_KEY"

run_select "$BOARD_ANCHOR" payot "#payot" "@payments"
expect 'legacy multi-domain caller deduplicates domain_tag==#<service> and falls back to anchor' '0|@payments|@e2e+@payments' "$LAST_RC|$LAST_TAG|$LAST_KEY"
expect_not_contains 'dedup skips legacy domain lookup log' 'trying legacy domain key' "$LAST_STDOUT"

run_select "$BOARD_UMBRELLA" billy "@billing" "@billing"
expect 'duplicate anchor_domain_tag==domain_tag falls through to umbrella' '0|umbrella|@e2e+umbrella' "$LAST_RC|$LAST_TAG|$LAST_KEY"
expect_not_contains 'dedup skips anchor lookup log' 'trying anchor domain key' "$LAST_STDOUT"

run_select "$BOARD_UMBRELLA" billy "" ""
expect 'new caller without #<service> skips straight to umbrella' '0|umbrella|@e2e+umbrella' "$LAST_RC|$LAST_TAG|$LAST_KEY"

run_select '{}' billy "" ""
expect 'empty board fails with fail-missing' '1|fail-missing' "$LAST_RC|$LAST_DECISION"
expect_not_contains 'missing summary omits empty legacy domain bullet' 'Legacy domain key' "$LAST_SUMMARY"
expect_not_contains 'missing summary omits empty anchor bullet' 'Anchor domain key' "$LAST_SUMMARY"

run_select '{}' payot "#payot" "@payments"
expect 'empty board with anchor fails with fail-missing' '1|fail-missing' "$LAST_RC|$LAST_DECISION"
expect_not_contains 'missing summary omits deduplicated legacy domain bullet' 'Legacy domain key' "$LAST_SUMMARY"
expect_contains 'missing summary includes anchor bullet' "Anchor domain key: \`@e2e+@payments\`" "$LAST_SUMMARY"

run_state '{"state":"success","passed":10,"failed":0,"ranAt":"2026-12-18T00:00:00Z"}' '#billy' '@e2e+#billy'
expect 'state-check passes on success row' '0|' "$LAST_RC|$LAST_DECISION"

run_state '{"state":"failure","passed":10,"failed":0,"reds":["@banking (other commit)","@core (missing)"],"ranAt":"2026-12-18T00:00:00Z"}' '#scrooge' '@e2e+#scrooge'
expect 'state-check fails on folded failure with failed=0' '1|fail-state' "$LAST_RC|$LAST_DECISION"
expect_contains 'state-check summary prints reds' "- Red domains: \`@banking (other commit), @core (missing)\`" "$LAST_SUMMARY"
expect_contains 'state-check log prints reds' 'reds=@banking (other commit), @core (missing)' "$LAST_STDOUT"

run_state '{"state":"failure","passed":5,"failed":2,"ranAt":"2026-12-18T00:00:00Z"}' '@billing' '@e2e+@billing'
expect 'state-check fails on plain failure row' '1|fail-state' "$LAST_RC|$LAST_DECISION"
expect_not_contains 'state-check omits reds line when absent' 'Red domains:' "$LAST_SUMMARY"

[ "$FAILURES" -eq 0 ] || { echo "$FAILURES test(s) failed"; exit 1; }
echo 'all tests passed'
