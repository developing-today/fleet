#!/usr/bin/env bash
# Coverage for fleet-tier-provision.sh (dezren39/fleet#128): the
# provisioning boundary for laptop-tier credentials inside a
# fleet-command job. Requesting a tier without its credential
# enrolled fails loudly by name before the command runs; a
# provisioned bearer is masked, written mode-0600, and never
# printed; tiers this step does not provision fail rather than
# silently skipping.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
provision="$here/fleet-tier-provision.sh"
action="$here/../actions/fleet-command/action.yml"
workflow="$here/../workflows/fleet-command.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

dummy="dummy-bearer-value-for-tests-only"

# run_provision <case-dir> [env assignments...] — runs the script
# in a clean environment rooted at the case dir; echoes nothing,
# leaves stdout/stderr in $case.out / $case.err and the exit code
# in the function's return.
run_provision() {
  local case_dir="$1"
  shift
  mkdir -p "$case_dir"
  : >"$case_dir/github-env"
  (
    cd "$case_dir"
    env -i PATH="$PATH" GITHUB_WORKSPACE="$case_dir" \
      GITHUB_ENV="$case_dir/github-env" FLEET_TIER_DIR="$case_dir/tiers" \
      "$@" bash "$provision" >"$case_dir/out" 2>"$case_dir/err"
  )
}

# (1) No tiers requested: a no-op even when a bearer value is in
# the environment — nothing is written, nothing is exported.
if ! run_provision "$work/no-tiers" COMMANDER_MACHINE_BEARER="$dummy"; then
  fail "no-tiers run exited non-zero"
fi
[ ! -e "$work/no-tiers/tiers" ] || fail "no-tiers run created the tier directory"
grep -q 'FLEET_COMMANDER_BEARER_FILE' "$work/no-tiers/github-env" &&
  fail "no-tiers run exported FLEET_COMMANDER_BEARER_FILE"
grep -q "$dummy" "$work/no-tiers/out" && fail "no-tiers run printed the bearer value"

# (2) t1 without an enrolled bearer: hard failure naming the
# missing Actions secret, and no credential file is left behind.
if run_provision "$work/t1-missing" LAPTOP_TIERS="t1"; then
  fail "t1 without a bearer exited zero"
fi
grep -q 'DESKTOP_COMMANDER_MACHINE_BEARER' "$work/t1-missing/err" ||
  fail "t1-missing failure does not name the missing Actions secret"
[ ! -e "$work/t1-missing/tiers/commander-machine-bearer" ] ||
  fail "t1-missing run left a bearer file behind"

# (3) t1 with a bearer: file written mode-0600 with the value, the
# value is registered as a mask, the only line carrying the value
# is the add-mask line, and the file path (never the value) is
# exported for later steps.
if ! run_provision "$work/t1-ok" LAPTOP_TIERS="t1" COMMANDER_MACHINE_BEARER="$dummy"; then
  fail "t1 with a bearer exited non-zero: $(cat "$work/t1-ok/err")"
fi
bearer_file="$work/t1-ok/tiers/commander-machine-bearer"
[ -f "$bearer_file" ] || fail "t1 run did not write the bearer file"
[ "$(cat "$bearer_file")" = "$dummy" ] || fail "bearer file content mismatch"
mode="$(stat -c '%a' "$bearer_file" 2>/dev/null || stat -f '%Lp' "$bearer_file")"
[ "$mode" = "600" ] || fail "bearer file mode is $mode, want 600"
grep -q "^::add-mask::$dummy\$" "$work/t1-ok/out" ||
  fail "t1 run did not emit the add-mask line for the bearer"
value_lines="$(grep -c "$dummy" "$work/t1-ok/out" || true)"
[ "$value_lines" = "1" ] ||
  fail "bearer value appears on $value_lines stdout lines, want exactly 1 (the add-mask line)"
grep -q "^FLEET_COMMANDER_BEARER_FILE=$bearer_file\$" "$work/t1-ok/github-env" ||
  fail "t1 run did not export FLEET_COMMANDER_BEARER_FILE"

# (4) t3 without an enrolled session proxy: hard failure naming
# the missing Actions secret, and nothing is exported.
if run_provision "$work/t3-missing" LAPTOP_TIERS="t3"; then
  fail "t3 without a session proxy exited zero"
fi
grep -q 'FLEET_T3_SESSION_PROXY' "$work/t3-missing/err" ||
  fail "t3-missing failure does not name the missing Actions secret"
grep -q 'HTTPS_PROXY' "$work/t3-missing/github-env" &&
  fail "t3-missing run exported HTTPS_PROXY"

dummy_proxy="http://dummy-proxy-credential-for-tests-only@proxy.invalid:3130"

# (4e) t3 with a session proxy: the value is registered as a
# mask, exported as HTTPS_PROXY into the job env file for later
# steps, appears on exactly one stdout line (the add-mask line),
# and no credential file is written anywhere.
if ! run_provision "$work/t3-ok" LAPTOP_TIERS="t3" SESSION_PROXY="$dummy_proxy"; then
  fail "t3 with a session proxy exited non-zero: $(cat "$work/t3-ok/err")"
fi
grep -q "^HTTPS_PROXY=$dummy_proxy\$" "$work/t3-ok/github-env" ||
  fail "t3 run did not export HTTPS_PROXY into the job env"
grep -q "^::add-mask::$dummy_proxy\$" "$work/t3-ok/out" ||
  fail "t3 run did not emit the add-mask line for the session proxy"
value_lines="$(grep -c "$dummy_proxy" "$work/t3-ok/out" || true)"
[ "$value_lines" = "1" ] ||
  fail "session proxy value appears on $value_lines stdout lines, want exactly 1 (the add-mask line)"
[ ! -e "$work/t3-ok/tiers" ] || fail "t3 run created a tier directory (T3 writes no file)"

# (4f) A session proxy containing a newline is refused and
# nothing is exported (log-mask safety).
if run_provision "$work/proxy-newline" LAPTOP_TIERS="t3" SESSION_PROXY="$(printf 'a\nb')"; then
  fail "newline session proxy exited zero"
fi
grep -q 'HTTPS_PROXY' "$work/proxy-newline/github-env" &&
  fail "newline session proxy exported HTTPS_PROXY"

dummy_token="dummy-token-value-for-tests-only"

# (4a) t2 without an enrolled token: hard failure naming the
# missing Actions secret, and no token file is left behind.
if run_provision "$work/t2-missing" LAPTOP_TIERS="t2" LAPTOP_AGENT_TOKEN_FILE="$work/t2-missing/token"; then
  fail "t2 without a token exited zero"
fi
grep -q 'LAPTOP_AGENT_TOKEN' "$work/t2-missing/err" ||
  fail "t2-missing failure does not name the missing Actions secret"
[ ! -e "$work/t2-missing/token" ] ||
  fail "t2-missing run left a token file behind"

# (4b) t2 with a token, at the consumer's fixed default path
# ($HOME/tools/laptop-agent-token): file written mode-0600 with
# the value, the value masked, and the value on exactly one
# stdout line (the add-mask line).
if ! run_provision "$work/t2-ok" LAPTOP_TIERS="t2" LAPTOP_AGENT_TOKEN="$dummy_token" HOME="$work/t2-ok/home"; then
  fail "t2 with a token exited non-zero: $(cat "$work/t2-ok/err")"
fi
token_file="$work/t2-ok/home/tools/laptop-agent-token"
[ -f "$token_file" ] || fail "t2 run did not write the token file at the consumer's default path"
[ "$(cat "$token_file")" = "$dummy_token" ] || fail "token file content mismatch"
mode="$(stat -c '%a' "$token_file" 2>/dev/null || stat -f '%Lp' "$token_file")"
[ "$mode" = "600" ] || fail "token file mode is $mode, want 600"
grep -q "^::add-mask::$dummy_token\$" "$work/t2-ok/out" ||
  fail "t2 run did not emit the add-mask line for the token"
value_lines="$(grep -c "$dummy_token" "$work/t2-ok/out" || true)"
[ "$value_lines" = "1" ] ||
  fail "token value appears on $value_lines stdout lines, want exactly 1 (the add-mask line)"

# (4c) t1+t2 together: both credentials are provisioned.
if ! run_provision "$work/t1t2" LAPTOP_TIERS="t1,t2" COMMANDER_MACHINE_BEARER="$dummy" LAPTOP_AGENT_TOKEN="$dummy_token" LAPTOP_AGENT_TOKEN_FILE="$work/t1t2/token"; then
  fail "t1,t2 run exited non-zero: $(cat "$work/t1t2/err")"
fi
[ -f "$work/t1t2/tiers/commander-machine-bearer" ] || fail "t1,t2 run did not write the bearer file"
[ -f "$work/t1t2/token" ] || fail "t1,t2 run did not write the token file"

# (4d) A token containing a newline is refused (log-mask safety).
if run_provision "$work/token-newline" LAPTOP_TIERS="t2" LAPTOP_AGENT_TOKEN="$(printf 'a\nb')" LAPTOP_AGENT_TOKEN_FILE="$work/token-newline/token"; then
  fail "newline token exited zero"
fi
[ ! -e "$work/token-newline/token" ] ||
  fail "newline token left a file behind"

# (4h) t1+t2+t3 together: all three tiers are provisioned.
if ! run_provision "$work/t1t2t3" LAPTOP_TIERS="t1,t2,t3" COMMANDER_MACHINE_BEARER="$dummy" LAPTOP_AGENT_TOKEN="$dummy_token" LAPTOP_AGENT_TOKEN_FILE="$work/t1t2t3/token" SESSION_PROXY="$dummy_proxy"; then
  fail "t1,t2,t3 run exited non-zero: $(cat "$work/t1t2t3/err")"
fi
[ -f "$work/t1t2t3/tiers/commander-machine-bearer" ] || fail "t1,t2,t3 run did not write the bearer file"
[ -f "$work/t1t2t3/token" ] || fail "t1,t2,t3 run did not write the token file"
grep -q "^HTTPS_PROXY=$dummy_proxy\$" "$work/t1t2t3/github-env" ||
  fail "t1,t2,t3 run did not export HTTPS_PROXY"

# (5) Unknown tier and empty entries are usage errors.
if run_provision "$work/t9" LAPTOP_TIERS="t9"; then
  fail "unknown tier t9 exited zero"
fi
if run_provision "$work/empty-entry" LAPTOP_TIERS="t1,,t1" COMMANDER_MACHINE_BEARER="$dummy"; then
  fail "empty tier entry exited zero"
fi

# (6) A bearer containing a newline is refused (log-mask safety).
if run_provision "$work/newline" LAPTOP_TIERS="t1" COMMANDER_MACHINE_BEARER="$(printf 'a\nb')"; then
  fail "newline bearer exited zero"
fi
[ ! -e "$work/newline/tiers/commander-machine-bearer" ] ||
  fail "newline bearer left a file behind"

# (7) Arguments are a usage error (strict contract).
if (LAPTOP_TIERS="t1" bash "$provision" t1 >"$work/args.out" 2>"$work/args.err"); then
  fail "passing an argument exited zero"
fi

# (8) Wiring: the action declares the inputs and runs the step
# before Run command; the workflow declares the dispatch input and
# the optional secret and passes both to the action.
grep -Fq 'laptop_tiers:' "$action" || fail "action does not declare the laptop_tiers input"
grep -Fq 'commander_machine_bearer:' "$action" || fail "action does not declare the commander_machine_bearer input"
grep -Fq 'fleet-tier-provision.sh' "$action" || fail "action does not run fleet-tier-provision.sh"
grep -Fq 'COMMANDER_MACHINE_BEARER: ${{ inputs.commander_machine_bearer }}' "$action" ||
  fail "action does not pass the bearer to the step via the environment"
provision_line=$(grep -nF 'name: Provision laptop tier credentials' "$action" | head -1 | cut -d: -f1)
run_line=$(grep -nF -- '- name: Run command' "$action" | head -1 | cut -d: -f1)
[ -n "$provision_line" ] && [ -n "$run_line" ] || fail "could not locate provision/run steps"
[ "$provision_line" -lt "$run_line" ] ||
  fail "provision step does not precede Run command (provision=$provision_line run=$run_line)"
grep -Fq 'DESKTOP_COMMANDER_MACHINE_BEARER' "$workflow" ||
  fail "workflow does not reference the DESKTOP_COMMANDER_MACHINE_BEARER secret"
grep -Fq 'commander_machine_bearer: ${{ secrets.DESKTOP_COMMANDER_MACHINE_BEARER }}' "$workflow" ||
  fail "workflow does not pass the bearer secret to the action"
grep -Fq 'laptop_tiers: ${{ inputs.laptop_tiers }}' "$workflow" ||
  fail "workflow does not pass laptop_tiers to the action"
grep -Fq 'laptop_agent_token:' "$action" || fail "action does not declare the laptop_agent_token input"
grep -Fq 'LAPTOP_AGENT_TOKEN: ${{ inputs.laptop_agent_token }}' "$action" ||
  fail "action does not pass the token to the step via the environment"
grep -Fq 'LAPTOP_AGENT_TOKEN' "$workflow" ||
  fail "workflow does not reference the LAPTOP_AGENT_TOKEN secret"
grep -Fq 'laptop_agent_token: ${{ secrets.LAPTOP_AGENT_TOKEN }}' "$workflow" ||
  fail "workflow does not pass the token secret to the action"

grep -Fq 'session_proxy:' "$action" || fail "action does not declare the session_proxy input"
grep -Fq 'SESSION_PROXY: ${{ inputs.session_proxy }}' "$action" ||
  fail "action does not pass the session proxy to the step via the environment"
grep -Fq 'FLEET_T3_SESSION_PROXY' "$workflow" ||
  fail "workflow does not reference the FLEET_T3_SESSION_PROXY secret"
grep -Fq 'session_proxy: ${{ secrets.FLEET_T3_SESSION_PROXY }}' "$workflow" ||
  fail "workflow does not pass the session-proxy secret to the action"

echo "test-fleet-tier-provision: all checks passed"
