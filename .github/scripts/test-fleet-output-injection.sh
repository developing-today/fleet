#!/usr/bin/env bash
# Regression test for GITHUB_OUTPUT injection guards
# (dezren39/fleet#154, #155; ported from developing-today/fleet
# PRs #31 and #28, Lane S). Static wiring test in the house style
# of test-fleet-command-log.sh: the guards must exist and must
# precede the output writes they protect.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$here/fleet-cache-settings.sh"
dispatch_test="$here/../workflows/fleet-dispatch-test.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -f "$action" ] || fail "action.yml not found at $action"
[ -f "$dispatch_test" ] || fail "fleet-dispatch-test.yml not found"

# (1) Cache-settings step rejects control characters in the prefix
# and delimiter lines in the extras (dezren39/fleet#154).
grep -Fq 'CACHE_PREFIX and RUNNER_OS must not contain control characters' "$action" ||
  fail "fleet-cache-settings.sh lacks the CACHE_PREFIX control-character guard"
grep -Fq 'EXTRA_CACHE_PATHS must not contain the FLEET_CACHE_PATHS delimiter line' "$action" ||
  fail "fleet-cache-settings.sh lacks the EXTRA_CACHE_PATHS delimiter guard"
grep -Fq 'EXTRA_RESTORE_KEYS must not contain the FLEET_CACHE_KEYS delimiter line' "$action" ||
  fail "fleet-cache-settings.sh lacks the EXTRA_RESTORE_KEYS delimiter guard"

guard_line=$(grep -nF 'CACHE_PREFIX and RUNNER_OS must not contain control characters' "$action" | head -1 | cut -d: -f1)
key_line=$(grep -nF "printf 'key=%s" "$action" | head -1 | cut -d: -f1)
[ -n "$guard_line" ] && [ -n "$key_line" ] && [ "$guard_line" -lt "$key_line" ] ||
  fail "CACHE_PREFIX guard does not precede the key= output write"

# (2) Dispatch-test fetch step rejects control characters in the
# store-sourced submodule/ref before writing outputs (#155).
grep -Fq 'dispatch store row contains control characters in submodule/ref' "$dispatch_test" ||
  fail "fleet-dispatch-test.yml lacks the submodule/ref control-character guard"

guard_line=$(grep -nF 'dispatch store row contains control characters' "$dispatch_test" | head -1 | cut -d: -f1)
out_line=$(grep -nF 'echo "submodule=$submodule"' "$dispatch_test" | head -1 | cut -d: -f1)
[ -n "$guard_line" ] && [ -n "$out_line" ] && [ "$guard_line" -lt "$out_line" ] ||
  fail "submodule/ref guard does not precede the GITHUB_OUTPUT writes"

# (3) The guard pattern itself: a newline-bearing value matches
# [[:cntrl:]], a plain value does not.
case "$(printf 'x\ninjected=1')" in
*[[:cntrl:]]*) ;;
*) fail "control-character pattern does not match a newline" ;;
esac
case "fleet-deps-v1" in
*[[:cntrl:]]*) fail "control-character pattern matches a plain prefix" ;;
esac
case $'\n'"a"$'\n'FLEET_CACHE_PATHS$'\n'"injected=1"$'\n' in
*$'\n'FLEET_CACHE_PATHS$'\n'*) ;;
*) fail "delimiter pattern does not match an embedded delimiter line" ;;
esac

echo "PASS: GITHUB_OUTPUT injection guards present and ordered"
