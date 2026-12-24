#!/usr/bin/env bash
# Regression test for GITHUB_OUTPUT injection guards
# (dezren39/fleet#154, #155; developing-today/code#30272 sync).
# In this fork the cache guard lives in fleet-cache-settings.sh
# (PR #31); the dispatch-test guard is inline in the workflow.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cache="$here/fleet-cache-settings.sh"
dispatch_test="$here/../workflows/fleet-dispatch-test.yml"
fail() { echo "FAIL: $*" >&2; exit 1; }
[ -f "$cache" ] || fail "fleet-cache-settings.sh not found"
[ -f "$dispatch_test" ] || fail "fleet-dispatch-test.yml not found"
grep -Fq 'CACHE_PREFIX and RUNNER_OS must not contain control characters' "$cache" ||
  fail "fleet-cache-settings.sh lacks the CACHE_PREFIX control-character guard"
grep -Fq 'dispatch store row contains control characters in submodule/ref' "$dispatch_test" ||
  fail "fleet-dispatch-test.yml lacks the submodule/ref control-character guard"
guard_line=$(grep -nF 'dispatch store row contains control characters' "$dispatch_test" | head -1 | cut -d: -f1)
out_line=$(grep -nF 'echo "submodule=$submodule"' "$dispatch_test" | head -1 | cut -d: -f1)
[ -n "$guard_line" ] && [ -n "$out_line" ] && [ "$guard_line" -lt "$out_line" ] ||
  fail "submodule/ref guard does not precede the GITHUB_OUTPUT writes"
case "$(printf 'x\ninjected=1')" in
*[[:cntrl:]]*) ;;
*) fail "control-character pattern does not match a newline" ;;
esac
case "fleet-deps-v1" in
*[[:cntrl:]]*) fail "control-character pattern matches a plain prefix" ;;
esac
echo "PASS: GITHUB_OUTPUT injection guards present and ordered"
