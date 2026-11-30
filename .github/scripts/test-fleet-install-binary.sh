#!/usr/bin/env bash
# Coverage for fleet-install-binary.sh (dezren39/fleet#144): the
# fleet-command surface installs the pinned fleet binary into a job
# that asks for it (a laptop_tiers dispatch, or FLEET_INSTALL_BINARY=1),
# verified against the release's published sha256, and puts it on
# PATH for later steps. Unrequested: a no-op. Corrupt download: a
# loud failure with nothing installed. The download is stubbed via a
# PATH shim for curl serving fixture files, so the test never touches
# the network.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
install_script="$here/fleet-install-binary.sh"
action="$here/../actions/fleet-command/action.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Fixture release: a stand-in "fleet" binary + its published sha256.
fixtures="$work/fixtures"
mkdir -p "$fixtures"
printf '#!/bin/sh\necho "fleet 0.1.0-test"\n' >"$fixtures/fleet-x86_64-linux-musl"
chmod +x "$fixtures/fleet-x86_64-linux-musl"
(
  cd "$fixtures"
  sha256sum fleet-x86_64-linux-musl >fleet-x86_64-linux-musl.sha256
)

# curl shim: serves $FIXTURE_DIR/<basename of URL> to the -o target
# and records every invocation in $CURL_CALLS.
shim="$work/shim"
mkdir -p "$shim"
cat >"$shim/curl" <<'SHIM'
#!/bin/sh
echo "curl $*" >>"$CURL_CALLS"
out=""
url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
src="$FIXTURE_DIR/$(basename "$url")"
[ -f "$src" ] || exit 22
cp "$src" "$out"
SHIM
chmod +x "$shim/curl"

# run_install <case-dir> [env assignments...] — runs the script in a
# clean environment rooted at the case dir with the curl shim first
# on PATH; stdout/stderr land in $case.out / $case.err.
run_install() {
  local case_dir="$1"
  shift
  mkdir -p "$case_dir"
  : >"$case_dir/github-path"
  : >"$case_dir/curl-calls"
  (
    cd "$case_dir"
    env -i PATH="$shim:$PATH" GITHUB_WORKSPACE="$case_dir" \
      GITHUB_PATH="$case_dir/github-path" \
      FIXTURE_DIR="$fixtures" CURL_CALLS="$case_dir/curl-calls" \
      FLEET_BIN_DIR="$case_dir/bin" \
      FLEET_DOWNLOAD_BASE="https://example.invalid/releases" \
      "$@" bash "$install_script" >"$case_dir/out" 2>"$case_dir/err"
  )
}

# (1) Nothing requested: a no-op — no download, no install, no PATH.
if ! run_install "$work/no-request"; then
  fail "no-request run exited non-zero"
fi
[ ! -e "$work/no-request/bin" ] || fail "no-request run created the bin directory"
[ ! -s "$work/no-request/curl-calls" ] || fail "no-request run downloaded something"
[ ! -s "$work/no-request/github-path" ] || fail "no-request run appended to GITHUB_PATH"

# (2) laptop_tiers named: the pinned binary is installed, checksum
# verified, executable, and its directory is on GITHUB_PATH.
if ! run_install "$work/tiers" LAPTOP_TIERS="t1"; then
  fail "tiers run exited non-zero: $(cat "$work/tiers/err")"
fi
[ -x "$work/tiers/bin/fleet" ] || fail "tiers run did not install an executable fleet"
[ "$("$work/tiers/bin/fleet" --version)" = "fleet 0.1.0-test" ] \
  || fail "installed fleet does not run"
grep -q "^$work/tiers/bin\$" "$work/tiers/github-path" \
  || fail "tiers run did not append the bin directory to GITHUB_PATH"
grep -q 'fleet-static-74eee89' "$work/tiers/out" \
  || fail "tiers run did not report the pinned release tag"

# (3) FLEET_INSTALL_BINARY=1 alone also requests the install.
if ! run_install "$work/opt-in" FLEET_INSTALL_BINARY="1"; then
  fail "opt-in run exited non-zero: $(cat "$work/opt-in/err")"
fi
[ -x "$work/opt-in/bin/fleet" ] || fail "opt-in run did not install fleet"

# (4) Corrupt download: the checksum fails, the step fails loudly,
# and no binary is installed.
cp "$fixtures/fleet-x86_64-linux-musl" "$work/good-binary"
printf 'corrupted' >>"$fixtures/fleet-x86_64-linux-musl"
if run_install "$work/corrupt" LAPTOP_TIERS="t1"; then
  fail "corrupt download exited zero"
fi
grep -qi 'checksum mismatch' "$work/corrupt/err" \
  || fail "corrupt failure does not name the checksum mismatch"
[ ! -e "$work/corrupt/bin/fleet" ] || fail "corrupt run left a fleet binary installed"
cp "$work/good-binary" "$fixtures/fleet-x86_64-linux-musl"

# (5) Arguments are a usage error.
mkdir -p "$work/args"
if (cd "$work/args" && env -i PATH="$PATH" bash "$install_script" bogus >out 2>err); then
  fail "argument run exited zero"
fi
grep -q 'takes no arguments' "$work/args/err" \
  || fail "argument failure does not name the usage error"

# (6) The action wires the installer in before the command runs,
# gated on the same laptop_tiers opt-in as tier provisioning.
grep -q 'fleet-install-binary.sh' "$action" \
  || fail "fleet-command action does not invoke fleet-install-binary.sh"
grep -q "inputs.laptop_tiers != ''" "$action" \
  || fail "fleet-command action does not gate steps on laptop_tiers"

echo "fleet-install-binary: all cases passed"
