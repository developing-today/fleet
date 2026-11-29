#!/usr/bin/env bash
# Regression test for the fleet-command dispatch-error labelling
# (code#16956): a dispatched cargo command that dies on manifest
# resolution (wrong workspace root, package/features spec outside
# the workspace) exits 101 before any test executes, yet the run
# concluded FAILURE indistinguishably from a real test verdict.
# The composite action must therefore carry a "Report dispatch
# error" step, gated on failure(), immediately after "Run
# command", that greps the tee'd command log for cargo's
# pre-compilation signatures and — only on a match — emits the
# `Fleet dispatch error (no tests executed)` error annotation
# plus a step-summary section. This is a static wiring test over
# action.yml plus a functional check of the classification grep
# against synthetic logs; the behavioral proof is a dispatched
# run whose failure carries the label (see code#16956).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/../actions/fleet-command/action.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -f "$action" ] || fail "action.yml not found at $action"

signatures=(
  'did not match any packages'
  'cannot specify features for packages outside of workspace'
  'failed to load manifest for workspace member'
  'the manifest-path must be a path to a Cargo.toml file'
  'could not find specification'
)

# (1) The report step exists, gated on failure().
grep -Fq 'name: Report dispatch error' "$action" ||
  fail "no 'Report dispatch error' step in the fleet-command action"
grep -Fq 'if: ${{ failure() }}' "$action" ||
  fail "Report dispatch error step is not gated on failure()"

# (2) It reads the tee'd command log and emits the label.
grep -Fq 'command_log="$GITHUB_WORKSPACE/.fleet/fleet-command.log"' "$action" ||
  fail "fleet-command.log path missing from the action"
grep -Fq '::error title=Fleet dispatch error (no tests executed)' "$action" ||
  fail "dispatch-error annotation title missing"
grep -Fq '## Fleet dispatch error' "$action" ||
  fail "dispatch-error step-summary heading missing"

# (3) Every classification signature is present in the action.
for sig in "${signatures[@]}"; do
  grep -Fq -- "-e '$sig'" "$action" ||
    fail "classification signature missing from action.yml: $sig"
done

# (4) Order: Run command precedes the report step, which precedes
# the log upload — the report must inspect the log before the
# upload step publishes it, and can only run after the command.
run_line=$(grep -nF -- '- name: Run command' "$action" | head -1 | cut -d: -f1)
report_line=$(grep -nF 'name: Report dispatch error' "$action" | head -1 | cut -d: -f1)
upload_line=$(grep -nF 'Upload command log on failure or cancellation' "$action" | head -1 | cut -d: -f1)
[ -n "$run_line" ] && [ -n "$report_line" ] && [ -n "$upload_line" ] ||
  fail "could not locate run/report/upload steps"
[ "$run_line" -lt "$report_line" ] && [ "$report_line" -lt "$upload_line" ] ||
  fail "steps out of order: run=$run_line report=$report_line upload=$upload_line"

# (4b) code#17018 wiring: the action provisions nix on macOS
# (the gap that produced the first exit-127 dispatch), the Run
# command step records its exit code in the preserved log, and
# the report step carries the exit-127 classification branch.
grep -Fq 'name: Install Nix on macOS' "$action" ||
  fail "no 'Install Nix on macOS' step in the fleet-command action"
grep -Fq 'DeterminateSystems/nix-installer-action@3138316df39ed29be04236d7ffc686fa525866aa' "$action" ||
  fail "nix installer action pin missing from the fleet-command action"
grep -Fq '[fleet-command] command exit code: $command_status' "$action" ||
  fail "Run command step does not record its exit code in the command log"
grep -Fq 'command exit code: 127' "$action" ||
  fail "exit-127 classification guard missing from the report step"
grep -Fq 'command not found (exit 127)' "$action" ||
  fail "exit-127 classification class label missing from the report step"

# (5) Functional: the classification grep matches cargo's
# pre-compilation errors and does not match a genuine test
# failure's output.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

classify() {
  grep -m 1 -F \
    -e 'did not match any packages' \
    -e 'cannot specify features for packages outside of workspace' \
    -e 'failed to load manifest for workspace member' \
    -e 'the manifest-path must be a path to a Cargo.toml file' \
    -e 'could not find specification' \
    "$1" || true
}

printf 'error: package ID specification %s did not match any packages\n' "'fleet-queue'" > "$tmp/root.log"
[ -n "$(classify "$tmp/root.log")" ] ||
  fail "classification misses the wrong-workspace-root signature"

printf 'error: cannot specify features for packages outside of workspace\n' > "$tmp/features.log"
[ -n "$(classify "$tmp/features.log")" ] ||
  fail "classification misses the features-outside-workspace signature"

{
  printf 'running 106 tests\n'
  printf 'test ladder::tests::recently_handed_prefers_lowest_issue ... FAILED\n'
  printf 'test result: FAILED. 104 passed; 2 failed; 0 ignored\n'
} > "$tmp/genuine.log"
[ -z "$(classify "$tmp/genuine.log")" ] ||
  fail "classification matches a genuine test failure — it must not"

# (6) Functional (code#17018): the exit-127 branch labels only
# when the recorded exit code is 127 AND a command-not-found line
# is present AND no test-execution marker appears in the log.
classify127() {
  local log="$1"
  grep -q '^\[fleet-command\] command exit code: 127$' "$log" || return 1
  grep -m 1 -F -e 'command not found' "$log" >/dev/null || return 1
  if grep -q -F \
    -e 'test result:' \
    -e '--- PASS' \
    -e 'tests passed' \
    -e 'Test Files' \
    "$log"; then
    return 1
  fi
  return 0
}

{
  printf 'bash: nix: command not found\n'
  printf '[fleet-command] command exit code: 127\n'
} > "$tmp/notfound.log"
classify127 "$tmp/notfound.log" ||
  fail "exit-127 classification misses the plain command-not-found log"

{
  printf 'running 5 tests\n'
  printf 'test result: ok. 5 passed; 0 failed\n'
  printf 'bash: missingtool: command not found\n'
  printf '[fleet-command] command exit code: 127\n'
} > "$tmp/compound.log"
classify127 "$tmp/compound.log" &&
  fail "exit-127 classification labels a command that ran tests first — it must not"

{
  printf 'bash: nix: command not found\n'
  printf '[fleet-command] command exit code: 126\n'
} > "$tmp/exit126.log"
classify127 "$tmp/exit126.log" &&
  fail "exit-127 classification labels a non-127 exit — it must not"

{
  printf 'bash: line 1: /opt/tool: Permission denied\n'
  printf '[fleet-command] command exit code: 127\n'
} > "$tmp/no127line.log"
classify127 "$tmp/no127line.log" &&
  fail "exit-127 classification labels without a command-not-found line — it must not"

echo "PASS: fleet-command action labels pre-test dispatch errors"
