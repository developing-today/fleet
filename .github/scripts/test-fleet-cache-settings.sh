#!/usr/bin/env bash
# Coverage for fleet-cache-settings.sh (code#16819): the cache key
# names a dependency set, never a checkout ref, and the dependency
# hash sees bun.lock/bun.lockb.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
settings="$here/fleet-cache-settings.sh"
action="$here/../actions/fleet-command/action.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

run_settings() {
  # $1 = target fixture dir; echoes the computed key; the step's
  # GITHUB_OUTPUT/GITHUB_ENV land in $1.out / $1.env.
  local target="$1"
  : >"$target.out"
  : >"$target.env"
  (
    cd "$work"
    TARGET_DIR="$target" \
      CACHE_PREFIX="fleet-deps-v1" \
      RUNNER_OS="Linux" \
      FLEET_CACHE_ROOT="$work/cache-root" \
      GITHUB_ENV="$target.env" \
      GITHUB_OUTPUT="$target.out" \
      bash "$settings" >/dev/null
  )
  sed -n 's/^key=//p' "$target.out"
}

fixture_a="$work/a"
mkdir -p "$fixture_a"
printf 'lock-a\n' >"$fixture_a/Cargo.lock"
printf 'bun-lock-a\n' >"$fixture_a/bun.lock"
key_a="$(run_settings "$fixture_a")"

# Key shape: prefix-OS-hash, no ref segment.
[[ "$key_a" =~ ^fleet-deps-v1-Linux-[0-9a-f]{20}$ ]] ||
  fail "key '$key_a' is not prefix-OS-hash (a ref or other segment crept in)"

# Same dependency set, different checkout content elsewhere: the
# hash only reads lockfiles, so unrelated files cannot move the key.
fixture_b="$work/b"
mkdir -p "$fixture_b"
printf 'lock-a\n' >"$fixture_b/Cargo.lock"
printf 'bun-lock-a\n' >"$fixture_b/bun.lock"
printf 'unrelated\n' >"$fixture_b/README.md"
key_b="$(run_settings "$fixture_b")"
[ "$key_a" = "$key_b" ] ||
  fail "identical lockfiles produced different keys: $key_a vs $key_b"

# bun.lock is part of the dependency set: changing it must rekey.
printf 'bun-lock-b\n' >"$fixture_b/bun.lock"
key_b2="$(run_settings "$fixture_b")"
[ "$key_a" != "$key_b2" ] ||
  fail "changing bun.lock did not change the key ($key_a)"

# So must Cargo.lock.
printf 'bun-lock-a\n' >"$fixture_b/bun.lock"
printf 'lock-b\n' >"$fixture_b/Cargo.lock"
key_b3="$(run_settings "$fixture_b")"
[ "$key_a" != "$key_b3" ] ||
  fail "changing Cargo.lock did not change the key ($key_a)"

# Restore keys: caller keys first (none here), then the legacy
# per-ref prefix for this hash. The bare OS prefix is NOT a
# fallback (upstream dezren39/fleet 0a9136d, code#16819).
grep -Fq "fleet-deps-v1-Linux-${key_a##*-}-" "$fixture_a.out" ||
  fail "restore keys lack the legacy per-ref prefix for the hash"
if grep -Fxq "fleet-deps-v1-Linux-" "$fixture_a.out"; then
  fail "restore keys contain the dropped bare OS prefix"
fi
grep -Fq ".fleet/cache/bun" "$fixture_a.out" ||
  fail "cache paths lost the bun cache dir"
grep -Fq "CARGO_HOME=$work/cache-root/cargo" "$fixture_a.env" ||
  fail "GITHUB_ENV did not receive CARGO_HOME under the cache root"

# Caller extras pass through.
fixture_c="$work/c"
mkdir -p "$fixture_c"
printf 'lock-a\n' >"$fixture_c/Cargo.lock"
: >"$fixture_c.out"
: >"$fixture_c.env"
(
  cd "$work"
  TARGET_DIR="$fixture_c" \
    CACHE_PREFIX="fleet-deps-v1" \
    RUNNER_OS="Linux" \
    FLEET_CACHE_ROOT="$work/cache-root" \
    EXTRA_CACHE_PATHS="target/node_modules" \
    EXTRA_RESTORE_KEYS="custom-prefix-" \
    GITHUB_ENV="$fixture_c.env" \
    GITHUB_OUTPUT="$fixture_c.out" \
    bash "$settings" >/dev/null
)
grep -Fq "target/node_modules" "$fixture_c.out" ||
  fail "extra cache paths were dropped"
grep -Fq "custom-prefix-" "$fixture_c.out" ||
  fail "extra restore keys were dropped"

# Wiring: the action must call the tested script, and the old
# inline per-ref key computation must be gone.
grep -Fq 'bash "$GITHUB_WORKSPACE/.github/scripts/fleet-cache-settings.sh"' "$action" ||
  fail "fleet-command action does not use the tested cache settings script"
if grep -Fq 'dependency_hash}-${target_ref}' "$action"; then
  fail "fleet-command action still appends the target ref to the cache key"
fi

if TARGET_DIR="$fixture_a" CACHE_PREFIX="$(printf 'x\ninjected=1')" RUNNER_OS="Linux" \
  FLEET_CACHE_ROOT="$work/cache-root" GITHUB_ENV="$work/bad.env" GITHUB_OUTPUT="$work/bad.out" \
  bash "$settings" >/dev/null 2>&1; then
  fail "settings accepted a newline in CACHE_PREFIX (GITHUB_OUTPUT injection)"
fi
if TARGET_DIR="$fixture_a" CACHE_PREFIX="fleet-deps-v1" RUNNER_OS="Linux" \
  EXTRA_CACHE_PATHS="$(printf 'a\nFLEET_CACHE_PATHS\ninjected=1')" \
  FLEET_CACHE_ROOT="$work/cache-root" GITHUB_ENV="$work/bad2.env" GITHUB_OUTPUT="$work/bad2.out" \
  bash "$settings" >/dev/null 2>&1; then
  fail "settings accepted the heredoc delimiter inside EXTRA_CACHE_PATHS"
fi

echo "PASS: fleet cache keys name dependency sets (bun.lock included), never refs"
