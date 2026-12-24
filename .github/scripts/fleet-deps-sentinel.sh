#!/usr/bin/env bash
# fleet-deps-sentinel — verify a restored node_modules before the
# dispatched command trusts it (developing-today/code#16819).
#
# The fleet-command cache can restore a node_modules that was
# saved torn — a run cancelled mid-`bun install`, a prefix restore
# from a different dependency set. The target's own install step
# does not repair it: bun/npm treat a present package directory as
# installed, so a package whose files never fully landed (zod was
# the observed case: its entry resolved with `z` undefined) poisons
# every test file that imports it, and the failure reads as target
# breakage instead of executor breakage.
#
# The check is structural, per the #16819 direction: every
# top-level package in node_modules (scoped packages one level
# down) must carry a parseable package.json whose entry point —
# exports["."] first, then module, then main, then index.js —
# exists on disk. Any package failing the check marks the whole
# restore torn: node_modules is deleted, loudly, and the
# dispatched command's install step runs clean. A healthy restore
# is left untouched, and a target with no node_modules or no JS
# lockfile is out of scope. The sentinel never fails the job; a
# false positive costs one clean install, a false negative costs
# a misattributed test collapse.
#
# Environment:
#   FLEET_TARGET_DIR    target checkout (default: $GITHUB_WORKSPACE/target)

set -euo pipefail

log() { echo "[fleet-deps-sentinel] $*"; }

target_dir="${FLEET_TARGET_DIR:-${GITHUB_WORKSPACE:-$PWD}/target}"
node_modules="$target_dir/node_modules"

if [ ! -d "$node_modules" ]; then
  log "no node_modules under $target_dir; nothing to verify"
  exit 0
fi

lockfile_found=0
for lockfile in bun.lock bun.lockb package-lock.json pnpm-lock.yaml yarn.lock; do
  if [ -f "$target_dir/$lockfile" ]; then
    lockfile_found=1
    break
  fi
done
if [ "$lockfile_found" = 0 ]; then
  log "no JS lockfile in $target_dir; node_modules is not installer-managed here, leaving it alone"
  exit 0
fi

verdict="$(
  NODE_MODULES="$node_modules" python3 -c '
import json
import os
import pathlib
import sys

nm = pathlib.Path(os.environ["NODE_MODULES"])

def entry_candidates(pkg):
    exports = pkg.get("exports")
    if isinstance(exports, str):
        yield exports
    elif isinstance(exports, dict):
        dot = exports.get(".")
        if isinstance(dot, str):
            yield dot
        elif isinstance(dot, dict):
            for cond in ("import", "require", "default", "node"):
                value = dot.get(cond)
                if isinstance(value, str):
                    yield value
    for field in ("module", "main"):
        value = pkg.get(field)
        if isinstance(value, str):
            yield value
    yield "index.js"

def check(pkg_dir):
    manifest = pkg_dir / "package.json"
    if not manifest.is_file():
        return "missing package.json"
    try:
        pkg = json.loads(manifest.read_text())
    except (OSError, ValueError):
        return "unparseable package.json"
    candidates = list(entry_candidates(pkg))
    for candidate in candidates:
        # Strip only a leading "./" — lstrip("./") would also mangle
        # "../x" into "x" and ".hidden" into "hidden".
        rel = candidate[2:] if candidate.startswith("./") else candidate
        if not rel or rel.endswith("/"):
            continue
        if (pkg_dir / rel).is_file():
            return None
    # Torn only when NO candidate entry exists: exports conditions and
    # module/main/index.js are alternatives, not a checklist.
    return "no entry candidate on disk (" + ", ".join(candidates) + ")"

torn = []
checked = 0
for child in sorted(nm.iterdir()):
    if not child.is_dir() or child.name.startswith("."):
        continue
    pkg_dirs = []
    if child.name.startswith("@"):
        pkg_dirs = [d for d in sorted(child.iterdir()) if d.is_dir()]
    else:
        pkg_dirs = [child]
    for pkg_dir in pkg_dirs:
        checked += 1
        problem = check(pkg_dir)
        if problem:
            torn.append(f"{pkg_dir.relative_to(nm)}: {problem}")
print(f"checked={checked}")
for line in torn:
    print(f"torn={line}")
'
)"

checked="$(printf '%s\n' "$verdict" | sed -n 's/^checked=//p' | head -n 1)"
torn_count="$(printf '%s\n' "$verdict" | grep -c '^torn=' || true)"
if [ "${torn_count:-0}" -gt 0 ]; then
  printf '%s\n' "$verdict" | sed -n 's/^torn=/  torn package: /p'
  echo "::warning::[fleet-deps-sentinel] restored node_modules under $target_dir is torn ($torn_count of $checked packages incomplete, code#16819); discarding it so the command's install runs clean"
  rm -rf "$node_modules"
  log "discarded torn node_modules ($checked packages checked)"
else
  log "restored node_modules verified: $checked packages structurally complete"
fi
