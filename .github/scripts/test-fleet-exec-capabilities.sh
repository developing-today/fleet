#!/usr/bin/env bash
# Run the actual composite step. No GitHub token or live broker required.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export RUNNER_TEMP=$scratch
mkdir "$scratch/fleet-bin"
awk '
  /^    - name: Gate on the actions domain$/ { gate=1; next }
  gate && /^      run: \|$/ { body=1; next }
  body && /^        / { print substr($0, 9); next }
  body { exit }
' .github/actions/fleet-exec-session/action.yml >"$scratch/probe"
test -s "$scratch/probe"
cat >"$scratch/fleet-bin/fleet" <<'SCRIPT'
#!/usr/bin/env bash
set -eu
test "$1" = capabilities
case "$MODE" in
  slow)
    printf '{"domains":["actions"\n'
    sleep 0.05
    # A pipe to an early-closing reader cannot absorb the remaining body.
    printf ',"%1048576s"]}\n' other
    ;;
  missing) echo '{"domains":["other"]}' ;;
  failed) echo '{"domains":["actions"]}'; exit 9 ;;
esac
SCRIPT
chmod +x "$scratch/fleet-bin/fleet"
MODE=slow bash "$scratch/probe"
for mode in failed missing; do
  if MODE="$mode" bash "$scratch/probe" >"$scratch/out" 2>&1; then
    echo "probe accepted $mode" >&2
    exit 1
  fi
  if [[ $mode == failed ]]; then
    grep -F 'could not read fleet capabilities' "$scratch/out" >/dev/null
  else
    grep -F 'no actions domain' "$scratch/out" >/dev/null
  fi
done
echo 'PASS multi-write actions, absent domain and failed producer'
