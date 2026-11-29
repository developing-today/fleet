#!/usr/bin/env bash
# Check out the fleet-command target repository with a diagnosable fetch
# (code#16766).
#
# This replaces actions/checkout for the target repository only. Since
# 2026-11-29 ~10:40Z, actions/checkout's git fetch has been failing
# intermittently for branch refs: git exits 1, the action retries three
# times, and no git stderr reaches the run log, so a run whose command
# never executed is indistinguishable from a test failure without
# archaeology. This script performs the same shallow fetch in the open:
#
#   - every fetch attempt's output is captured to an error log;
#   - transient failures are retried with backoff (a "couldn't find
#     remote ref" answer is not transient for that ref shape and moves
#     straight to the next candidate: branch, then tag, then raw ref);
#   - on final failure the captured git output is printed into the step
#     log and the error log path is exported for the report step, so the
#     reason is diagnosable from the log alone;
#   - a retry that eventually succeeds still surfaces the earlier
#     attempts' errors as a warning, so intermittent failures leave a
#     trace even on green runs.
#
# Contract (environment):
#   TARGET_REPO   owner/repository (required)
#   TARGET_REF    normalized ref from normalize-fleet-command-ref.sh:
#                 blank (default branch), branch name, tag name, full
#                 refs/... path, refs/pull/N/{head,merge}, or a SHA
#   TARGET_DIR    checkout directory, relative to the working directory
#                 (default: target)
#   CHECKOUT_TOKEN  token for the fetch; may be empty for public/local
#                 remotes. Never printed (masked when non-empty).
#   FLEET_CHECKOUT_REMOTE_URL  full remote URL override (tests)
#   FLEET_CHECKOUT_ATTEMPTS    fetch attempts per candidate (default 4)
#   FLEET_CHECKOUT_DELAY       first retry delay in seconds, doubling
#                              (default 5)
# Outputs (when GITHUB_OUTPUT is set):
#   error_log     path of the captured fetch output (always set)
# Exit status: 0 on a completed checkout, 1 when every candidate fetch
# failed, 2 on a contract violation.
set -euo pipefail

repo="${TARGET_REPO:-}"
ref="${TARGET_REF:-}"
target_dir="${TARGET_DIR:-target}"
token="${CHECKOUT_TOKEN:-}"
attempts="${FLEET_CHECKOUT_ATTEMPTS:-4}"
delay="${FLEET_CHECKOUT_DELAY:-5}"

fail() { echo "::error::$1" >&2; exit "${2:-1}"; }

[ -n "$repo" ] || fail "TARGET_REPO is required" 2
[[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || fail "TARGET_REPO must be owner/repository (got '$repo')" 2
[[ "$attempts" =~ ^[0-9]+$ ]] && [ "$attempts" -ge 1 ] || fail "FLEET_CHECKOUT_ATTEMPTS must be a positive integer" 2
[[ "$delay" =~ ^[0-9]+$ ]] || fail "FLEET_CHECKOUT_DELAY must be a non-negative integer" 2
# The target directory is removed and recreated; refuse anything that
# could escape the workspace.
case "$target_dir" in
  ""|"."|"/"|*".."*) fail "TARGET_DIR must be a plain relative directory (got '$target_dir')" 2 ;;
esac

remote_url="${FLEET_CHECKOUT_REMOTE_URL:-https://github.com/${repo}.git}"

error_log="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/fleet-target-checkout-error.log"
: > "$error_log"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'error_log=%s\n' "$error_log" >> "$GITHUB_OUTPUT"
fi

if [ -n "$token" ]; then
  # GitHub's log masking: the token is replaced everywhere it appears,
  # including inside the captured fetch output printed below.
  printf '::add-mask::%s\n' "$token"
fi

rm -rf -- "$target_dir"
mkdir -p "$target_dir"
git init -q "$target_dir"
git -C "$target_dir" config --local gc.auto 0
git -C "$target_dir" remote add origin "$remote_url"
if [ -n "${GITHUB_WORKSPACE:-}" ]; then
  git config --global --add safe.directory "$PWD/$target_dir" 2>/dev/null || true
fi

# Authenticate the fetch the way actions/checkout does (an extraheader
# in a config file outside the checkout), without putting the token in
# the remote URL or on a command line. The config file is copied into
# the checkout's .git afterwards so later steps keep the same fetch
# access actions/checkout's persisted credentials gave them.
cred_file=""
git_auth=()
if [ -n "$token" ]; then
  cred_file="$(mktemp)"
  chmod 600 "$cred_file"
  b64="$(printf 'x-access-token:%s' "$token" | base64 | tr -d '\n')"
  git config --file "$cred_file" http.https://github.com/.extraheader "AUTHORIZATION: basic $b64"
  git_auth=(-c "include.path=$cred_file")
fi

# Candidate fetch sources, most specific first. A branch name also
# tries the tag of the same name, then the raw ref (a SHA or a ref the
# caller already qualified).
candidates=()
if [ -z "$ref" ]; then
  candidates=("HEAD")
elif [[ "$ref" == refs/* ]]; then
  candidates=("$ref")
elif [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
  candidates=("$ref")
else
  candidates=("refs/heads/$ref" "refs/tags/$ref" "$ref")
fi

fetched=""
fetch_tries=0
for src in "${candidates[@]}"; do
  attempt=1
  while [ "$attempt" -le "$attempts" ]; do
    fetch_tries=$((fetch_tries + 1))
    {
      echo "--- fetch attempt $attempt/$attempts: git fetch --depth=1 origin $src"
    } >> "$error_log"
    if git "${git_auth[@]}" -C "$target_dir" -c protocol.version=2 \
        fetch --no-tags --no-recurse-submodules --depth=1 origin "$src" >> "$error_log" 2>&1; then
      fetched="$src"
      break
    fi
    if grep -q "couldn't find remote ref" "$error_log"; then
      # Not transient for this candidate; try the next ref shape.
      echo "fetch source $src does not exist on the remote; trying the next candidate" >> "$error_log"
      break
    fi
    if [ "$attempt" -lt "$attempts" ]; then
      echo "fetch attempt $attempt for $src failed; retrying in ${delay}s" >&2
      sleep "$delay"
      delay=$((delay * 2))
    fi
    attempt=$((attempt + 1))
  done
  [ -n "$fetched" ] && break
done

if [ -z "$fetched" ]; then
  echo "::error::Fleet target checkout fetch failed for repo=$repo ref=${ref:-<default>}; git output follows."
  cat "$error_log"
  exit 1
fi

git -C "$target_dir" checkout -q --detach FETCH_HEAD

if [ -n "$cred_file" ]; then
  cp "$cred_file" "$target_dir/.git/fleet-credentials.config"
  git -C "$target_dir" config --local include.path "$PWD/$target_dir/.git/fleet-credentials.config"
  rm -f "$cred_file"
fi

if [ "$fetch_tries" -gt 1 ]; then
  echo "::warning::target checkout fetch needed $fetch_tries tries for repo=$repo ref=${ref:-<default>}; earlier attempt output:"
  cat "$error_log"
fi

echo "Checked out $repo ref=${ref:-<default>} at $(git -C "$target_dir" rev-parse HEAD)"
