#!/usr/bin/env bash
# fleet-cache-settings — compute the fleet-command action's cache
# environment, key, paths, and restore keys.
#
# Trust model (developing-today/code#16819): the cache key names a
# DEPENDENCY SET, never a checkout. The previous key appended the
# target ref, so every fresh branch ref missed the exact key and
# fell back to prefix restore — landing on whatever partially
# populated cache some other ref (or a cancelled run) had saved,
# including a torn node_modules that the target's own incremental
# `bun install` then trusted instead of repairing (zod resolving
# with `z` undefined across whole test files). Keying on the
# lockfile hash only means a fresh ref with the same dependencies
# hits the exact warm cache, and a dependency change misses
# cleanly instead of restoring a foreign dependency set under a
# familiar name.
#
# The dependency hash covers every lockfile/manifest the fleet's
# repos use — including bun.lock/bun.lockb, whose absence here
# made the hash blind to the JavaScript dependency set of
# bun-managed repos (the #16819 failure surface) — plus the
# rustc/go/nix versions. The cargo/go caches still cross refs and
# commands deliberately: cargo artifacts are fingerprinted, and
# fleet-executor-prep sweeps restored build scripts. Restored
# node_modules is guarded separately by fleet-deps-sentinel.sh.
#
# Restore keys keep one fallback after any caller-supplied keys:
# the legacy per-ref prefix for this same dependency hash (so the
# first runs after this change can still warm-start from a cache
# saved under the old key shape). The bare OS prefix fallback is
# dropped (upstream dezren39/fleet 0a9136d, code#16819): it could
# restore any cache saved for this OS, including a foreign
# dependency set, under a familiar name.
#
# Environment (inputs):
#   TARGET_DIR          target checkout directory (default: target)
#   CACHE_PREFIX        cache key prefix (default: fleet-deps-v1)
#   RUNNER_OS           runner OS segment (GitHub provides it)
#   EXTRA_CACHE_PATHS   newline-separated extra paths to cache
#   EXTRA_RESTORE_KEYS  newline-separated extra restore prefixes
#   GITHUB_ENV          file receiving the cache env assignments
#   GITHUB_OUTPUT       file receiving key/paths/restore_keys
#   FLEET_CACHE_ROOT    cache root (default: $GITHUB_WORKSPACE/.fleet/cache)

set -euo pipefail

target_dir="${TARGET_DIR:-target}"
cache_prefix="${CACHE_PREFIX:-fleet-deps-v1}"
runner_os="${RUNNER_OS:-Linux}"
extra_cache_paths="${EXTRA_CACHE_PATHS:-}"
extra_restore_keys="${EXTRA_RESTORE_KEYS:-}"

# key= is written as a single GITHUB_OUTPUT line and paths/restore_keys
# use fixed heredoc delimiters, so control characters in the prefix/OS
# or a delimiter line in the extras would inject extra outputs.
for value in "$cache_prefix" "$runner_os"; do
  case "$value" in
  *[[:cntrl:]]*)
    echo "CACHE_PREFIX and RUNNER_OS must not contain control characters" >&2
    exit 2
    ;;
  esac
done
case $'\n'"$extra_cache_paths"$'\n' in
*$'\n'FLEET_CACHE_PATHS$'\n'*)
  echo "EXTRA_CACHE_PATHS must not contain the FLEET_CACHE_PATHS delimiter line" >&2
  exit 2
  ;;
esac
case $'\n'"$extra_restore_keys"$'\n' in
*$'\n'FLEET_CACHE_KEYS$'\n'*)
  echo "EXTRA_RESTORE_KEYS must not contain the FLEET_CACHE_KEYS delimiter line" >&2
  exit 2
  ;;
esac

cache_root="${FLEET_CACHE_ROOT:-${GITHUB_WORKSPACE:-$PWD}/.fleet/cache}"
cargo_home="$cache_root/cargo"
cargo_target="$cache_root/cargo-target"
rustup_home="$cache_root/rustup"
go_path="$cache_root/go"
go_modcache="$go_path/pkg/mod"
go_cache="$go_path/build"
{
  printf 'CARGO_HOME=%s\n' "$cargo_home"
  printf 'CARGO_TARGET_DIR=%s\n' "$cargo_target"
  printf 'RUSTUP_HOME=%s\n' "$rustup_home"
  printf 'GOPATH=%s\n' "$go_path"
  printf 'GOMODCACHE=%s\n' "$go_modcache"
  printf 'GOCACHE=%s\n' "$go_cache"
} >>"${GITHUB_ENV:-/dev/null}"
mkdir -p "$cargo_home" "$cargo_target" "$rustup_home" "$go_modcache" "$go_cache"

dependency_hash="$(
  TARGET_DIR="$target_dir" python3 -c '
import hashlib
import os
import pathlib
import subprocess

root = pathlib.Path(os.environ.get("TARGET_DIR", "target"))
manifest_names = {
    "Cargo.lock", "go.mod", "go.sum", "go.work", "flake.lock",
    "rust-toolchain", "rust-toolchain.toml", "package-lock.json",
    "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb",
    "uv.lock", "poetry.lock", "requirements.txt", "Pipfile.lock",
}
digest = hashlib.sha256()
for path in sorted(p for p in root.rglob("*") if p.is_file() and p.name in manifest_names):
    digest.update(path.relative_to(root).as_posix().encode())
    digest.update(b"|")
    digest.update(path.read_bytes())
    digest.update(b"|")
for command in (("rustc", "--version"), ("go", "version"), ("nix", "--version")):
    try:
        version = subprocess.check_output(command, stderr=subprocess.STDOUT, text=True, timeout=5).strip()
    except (OSError, subprocess.SubprocessError):
        version = "unavailable"
    digest.update(" ".join(command).encode())
    digest.update(b"|")
    digest.update(version.encode())
    digest.update(b"|")
print(digest.hexdigest()[:20])
'
)"
cache_key="${cache_prefix}-${runner_os}-${dependency_hash}"
cache_paths="$(printf '%s\n' \
  ".fleet/cache/cargo" \
  ".fleet/cache/cargo-target" \
  ".fleet/cache/rustup" \
  ".fleet/cache/bun" \
  ".fleet/cache/go/pkg/mod" \
  ".fleet/cache/go/build")"
if [ -n "$extra_cache_paths" ]; then
  cache_paths="${cache_paths}"$'\n'"${extra_cache_paths}"
fi
restore_keys="$extra_restore_keys"
if [ -n "$restore_keys" ]; then
  restore_keys="${restore_keys}"$'\n'
fi
restore_keys="${restore_keys}${cache_prefix}-${runner_os}-${dependency_hash}-"
{
  printf 'key=%s\n' "$cache_key"
  printf 'paths<<FLEET_CACHE_PATHS\n%s\nFLEET_CACHE_PATHS\n' "$cache_paths"
  printf 'restore_keys<<FLEET_CACHE_KEYS\n%s\nFLEET_CACHE_KEYS\n' "$restore_keys"
} >>"${GITHUB_OUTPUT:-/dev/null}"
echo "fleet cache: key=$cache_key"
