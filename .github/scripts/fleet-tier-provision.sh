#!/usr/bin/env bash
# fleet-tier-provision — provision laptop-tier credentials inside a
# fleet-command job, by secret name (dezren39/fleet#128, T1 leg;
# developing-today/code#15651; T2 leg: developing-today/code#16368).
#
# A dispatched job starts with no enrolled-seat context: no secrets
# broker socket, no session broker, no token files. The laptop tiers
# therefore cannot resolve their credentials by name the way an
# enrolled seat does. This step is the dispatch surface's
# provisioner: when a dispatch opts in via the `laptop_tiers` input,
# it materializes the named credential inside the job before the
# command runs.
#
# T1 (commander): the credential is the fleet secret
# `desktop-commander.machine-bearer`. The workflow resolves it by
# name from the repository's Actions secrets
# (DESKTOP_COMMANDER_MACHINE_BEARER) and hands it to this step
# through the environment only — never as a dispatch input, a
# command argument, or a workflow_dispatch value (dispatch inputs
# and commands are visible in run metadata and logs; the code-side
# dispatch boundary refuses commands embedding this value,
# code#16161). The step masks the value, writes it to a mode-0600
# file under the job's .fleet directory, and exports the file's
# path — never the value — to later steps as
# FLEET_COMMANDER_BEARER_FILE. A dispatched command calls the T1
# route with the file's contents at run time; the value itself
# never appears in the command string, this step's output, or any
# log line (only the file's existence and mode are reported).
#
# T2 (http): the credential is the fleet secret
# `fleet.laptop-agent-token`. The T2 consumer contract is fixed:
# fleet-laptop-agent reads the token from a file at a fixed path —
# $HOME/tools/laptop-agent-token (fleet-config's default agrees) —
# with no environment override, so in-job provisioning means
# materializing that exact file. The workflow resolves the value by
# name from the repository's Actions secrets (LAPTOP_AGENT_TOKEN)
# and hands it to this step through the environment only, under the
# same never-in-dispatch rule as T1 (the code-side boundary refuses
# commands embedding this value too, code#16161). The step masks
# the value and writes it mode-0600; only the file's existence and
# mode are reported.
#
# Boundary: requesting a tier without its Actions secret enrolled
# is a hard failure that names the missing enrollment. That is the
# regression-pinned edge (test-fleet-tier-provision.sh): a dispatch
# that asks for a tier must never reach the command step and fail
# later with an opaque "secret unresolved" from inside the command.
#
# T3 is not provisioned here: its in-job leg is tracked on
# developing-today/code#16368, and naming it fails loudly rather
# than silently skipping a tier the dispatch asked for.
#
# Contract: no arguments; anything passed is a usage error.
# Environment (inputs):
#   LAPTOP_TIERS              comma-separated tier list (may be
#                             empty or unset: the step is a no-op)
#   COMMANDER_MACHINE_BEARER  the T1 bearer value, from the
#                             workflow's Actions-secret reference;
#                             required non-empty when t1 is named
#   LAPTOP_AGENT_TOKEN        the T2 token value, from the
#                             workflow's Actions-secret reference;
#                             required non-empty when t2 is named
#   LAPTOP_AGENT_TOKEN_FILE   T2 token file path override
#                             (default: $HOME/tools/laptop-agent-token,
#                             the consumer's fixed path)
#   FLEET_TIER_DIR            directory for provisioned material
#                             (default: $GITHUB_WORKSPACE/.fleet/tiers)
#   GITHUB_ENV                when set, FLEET_COMMANDER_BEARER_FILE
#                             is appended for later steps
set -euo pipefail

fail() {
  echo "::error::$1" >&2
  exit 1
}

[ $# -eq 0 ] || fail "fleet-tier-provision takes no arguments (got $#); tiers are named via LAPTOP_TIERS"

tiers_raw="${LAPTOP_TIERS:-}"
[ -n "$tiers_raw" ] || exit 0

want_t1=0
want_t2=0
IFS=',' read -ra tiers <<<"$tiers_raw"
for tier in "${tiers[@]}"; do
  case "$tier" in
    t1) want_t1=1 ;;
    t2) want_t2=1 ;;
    t3) fail "laptop tier $tier is not provisioned by this step yet (developing-today/code#16368); refusing to run the command with a tier it asked for silently missing" ;;
    "") fail "laptop_tiers has an empty entry (got '$tiers_raw'); name tiers as a comma-separated list such as 't1'" ;;
    *) fail "unknown laptop tier '$tier' in laptop_tiers (got '$tiers_raw'); known tiers: t1, t2 (t3 tracked on developing-today/code#16368)" ;;
  esac
done

if [ "$want_t1" -eq 1 ]; then
  bearer="${COMMANDER_MACHINE_BEARER:-}"
  [ -n "$bearer" ] \
    || fail "laptop_tiers includes t1 but no commander bearer was provisioned: the DESKTOP_COMMANDER_MACHINE_BEARER Actions secret is not set on the workflow repository (enroll the existing desktop-commander.machine-bearer value under that name; see docs/execution-surfaces.md)"
  case "$bearer" in
    *$'\n'* | *$'\r'*) fail "the provisioned commander bearer contains a newline; refusing to write credential material that could break log masking" ;;
  esac

  # Register the value as a log mask before anything else can print.
  # (GitHub also masks registered secret values automatically; this
  # covers the value arriving via a caller-supplied secret.)
  printf '::add-mask::%s\n' "$bearer"

  tier_dir="${FLEET_TIER_DIR:-${GITHUB_WORKSPACE:-$PWD}/.fleet/tiers}"
  mkdir -p "$tier_dir"
  chmod 700 "$tier_dir"
  bearer_file="$tier_dir/commander-machine-bearer"
  umask 077
  printf '%s' "$bearer" >"$bearer_file"
  chmod 600 "$bearer_file"

  if [ -n "${GITHUB_ENV:-}" ]; then
    printf 'FLEET_COMMANDER_BEARER_FILE=%s\n' "$bearer_file" >>"$GITHUB_ENV"
  fi

  mode="$(stat -c '%a' "$bearer_file" 2>/dev/null || stat -f '%Lp' "$bearer_file")"
  echo "T1 commander bearer provisioned by name (file: $bearer_file, mode $mode; value masked, never printed)"
fi

if [ "$want_t2" -eq 1 ]; then
  token="${LAPTOP_AGENT_TOKEN:-}"
  [ -n "$token" ] \
    || fail "laptop_tiers includes t2 but no laptop-agent token was provisioned: the LAPTOP_AGENT_TOKEN Actions secret is not set on the workflow repository (enroll the existing fleet.laptop-agent-token value under that name; see docs/execution-surfaces.md)"
  case "$token" in
    *$'\n'* | *$'\r'*) fail "the provisioned laptop-agent token contains a newline; refusing to write credential material that could break log masking" ;;
  esac

  # Same mask-first discipline as T1.
  printf '::add-mask::%s\n' "$token"

  # The consumer's path is fixed ($HOME/tools/laptop-agent-token);
  # the override exists for tests and nonstandard homes only.
  token_file="${LAPTOP_AGENT_TOKEN_FILE:-$HOME/tools/laptop-agent-token}"
  mkdir -p "$(dirname "$token_file")"
  umask 077
  printf '%s' "$token" >"$token_file"
  chmod 600 "$token_file"

  mode="$(stat -c '%a' "$token_file" 2>/dev/null || stat -f '%Lp' "$token_file")"
  echo "T2 laptop-agent token provisioned by name (file: $token_file, mode $mode; value masked, never printed)"
fi
