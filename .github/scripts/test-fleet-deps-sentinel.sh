#!/usr/bin/env bash
# Coverage for fleet-deps-sentinel.sh (code#16819): a restored
# node_modules with any structurally incomplete package is
# discarded; a healthy one is left byte-for-byte alone.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
sentinel="$here/fleet-deps-sentinel.sh"
action="$here/../actions/fleet-command/action.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

run_sentinel() {
  FLEET_TARGET_DIR="$1" bash "$sentinel" >/dev/null
}

healthy="$work/healthy"
mkdir -p "$healthy/node_modules/zod" "$healthy/node_modules/@scope/pkg"
printf '# bun lockfile v1\n' >"$healthy/bun.lock"
printf '{"name":"zod","version":"4.0.0","main":"index.js"}\n' >"$healthy/node_modules/zod/package.json"
printf 'exports.z = {};\n' >"$healthy/node_modules/zod/index.js"
printf '{"name":"@scope/pkg","version":"1.0.0","exports":{".":{"import":"./esm/index.js"}}}\n' \
  >"$healthy/node_modules/@scope/pkg/package.json"
mkdir -p "$healthy/node_modules/@scope/pkg/esm"
printf 'export {};\n' >"$healthy/node_modules/@scope/pkg/esm/index.js"
run_sentinel "$healthy"
[ -f "$healthy/node_modules/zod/index.js" ] ||
  fail "healthy node_modules was discarded"

alt_entry="$work/alt-entry"
mkdir -p "$alt_entry/node_modules/pkg"
printf '# bun lockfile v1\n' >"$alt_entry/bun.lock"
# First candidates missing, a later alternative present: entry fields
# are alternatives, so this restore is healthy and must be kept.
printf '{"name":"pkg","exports":{".":{"import":"./esm.mjs","require":"./cjs.cjs"}},"main":"missing.js"}\n' \
  >"$alt_entry/node_modules/pkg/package.json"
printf 'module.exports = {};\n' >"$alt_entry/node_modules/pkg/cjs.cjs"
run_sentinel "$alt_entry"
[ -f "$alt_entry/node_modules/pkg/cjs.cjs" ] ||
  fail "node_modules with a present alternative entry was discarded"

torn_entry="$work/torn-entry"
mkdir -p "$torn_entry/node_modules/zod"
printf '# bun lockfile v1\n' >"$torn_entry/bun.lock"
printf '{"name":"zod","version":"4.0.0","main":"dist/index.js"}\n' >"$torn_entry/node_modules/zod/package.json"
# dist/index.js never landed: the observed #16819 shape.
run_sentinel "$torn_entry"
[ ! -e "$torn_entry/node_modules" ] ||
  fail "node_modules with a missing entry file was kept"

torn_manifest="$work/torn-manifest"
mkdir -p "$torn_manifest/node_modules/left-pad"
printf 'placeholder = true\n' >"$torn_manifest/package-lock.json"
printf 'not a package\n' >"$torn_manifest/node_modules/left-pad/README.md"
run_sentinel "$torn_manifest"
[ ! -e "$torn_manifest/node_modules" ] ||
  fail "node_modules with a package missing package.json was kept"

unparseable="$work/unparseable"
mkdir -p "$unparseable/node_modules/zod"
printf '# bun lockfile v1\n' >"$unparseable/bun.lock"
printf '{truncated json\n' >"$unparseable/node_modules/zod/package.json"
run_sentinel "$unparseable"
[ ! -e "$unparseable/node_modules" ] ||
  fail "node_modules with an unparseable package.json was kept"

no_modules="$work/no-modules"
mkdir -p "$no_modules"
printf '# bun lockfile v1\n' >"$no_modules/bun.lock"
run_sentinel "$no_modules"
[ ! -e "$no_modules/node_modules" ] ||
  fail "sentinel invented a node_modules where none was restored"

no_lockfile="$work/no-lockfile"
mkdir -p "$no_lockfile/node_modules/zod"
printf '{"name":"zod","version":"4.0.0","main":"dist/index.js"}\n' >"$no_lockfile/node_modules/zod/package.json"
run_sentinel "$no_lockfile"
[ -d "$no_lockfile/node_modules" ] ||
  fail "node_modules without a JS lockfile was discarded (out of scope)"

# Wiring: the action must run the sentinel before the command.
grep -Fq 'bash "$sentinel"' "$action" ||
  fail "fleet-command action does not run the tested deps sentinel"
grep -Fq 'name: Verify restored JavaScript dependencies' "$action" ||
  fail "fleet-command action has no deps verification step"

echo "PASS: torn restored node_modules is discarded, healthy restores are untouched"
