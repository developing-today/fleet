#!/usr/bin/env bash
# fleet-install-binary — install the pinned fleet binary inside a
# fleet-command job (dezren39/fleet#144; unblocks the T1 end-to-end
# proof on dezren39/fleet#128).
#
# A dispatched job runs on the standard Fleet build image, which
# carries no `fleet` binary on PATH: any dispatched command that
# itself calls `fleet …` died with exit 127 ("fleet: command not
# found") — proven by dezren39/fleet run 46394129673, where the T1
# bearer provisioned cleanly and `fleet commander health` never ran.
#
# This step is the dispatch surface's installer: it fetches the
# pinned fleet-static release from developing-today/code — the same
# release artifact enrolled seats receive (muse-bootstrap's
# FLEET_URL) — verifies it against the release's published .sha256,
# installs it under the job's .fleet/bin, and puts that directory on
# PATH for later steps via GITHUB_PATH. The pin is exact: bumping it
# is a deliberate edit of FLEET_STATIC_TAG below (or an env override
# for a one-off proof dispatch), never a floating "latest".
#
# The step runs when the dispatch asks for it: the action invokes it
# when `laptop_tiers` is non-empty (the #128 proof shape), and a
# dispatch that needs `fleet` for any other reason can opt in with
# FLEET_INSTALL_BINARY=1 in the job environment. Invoked with
# neither, it is a no-op.
#
# The pinned release ships only the x86_64 Linux musl build. On any
# other OS/arch the step fails loudly when an install was requested,
# rather than letting the command die later with exit 127.
#
# Contract: no arguments; anything passed is a usage error.
# Environment (inputs):
#   LAPTOP_TIERS        named laptop tiers (non-empty requests the
#                       install, as for tier provisioning)
#   FLEET_INSTALL_BINARY  "1" requests the install on its own
#   FLEET_STATIC_TAG    release tag pin (default fleet-static-74eee89)
#   FLEET_BIN_DIR       install directory
#                       (default: $GITHUB_WORKSPACE/.fleet/bin)
#   GITHUB_PATH         when set, the install directory is appended
#                       for later steps
#   FLEET_DOWNLOAD_BASE override for the release download base URL
#                       (tests); default https://github.com/developing-today/code/releases/download
set -euo pipefail

fail() { echo "::error::$1" >&2; exit 1; }

[ $# -eq 0 ] || fail "fleet-install-binary takes no arguments (got $#); the install is requested via LAPTOP_TIERS or FLEET_INSTALL_BINARY"

if [ -z "${LAPTOP_TIERS:-}" ] && [ "${FLEET_INSTALL_BINARY:-}" != "1" ]; then
  exit 0
fi

tag="${FLEET_STATIC_TAG:-fleet-static-74eee89}"
asset="fleet-x86_64-linux-musl"
base="${FLEET_DOWNLOAD_BASE:-https://github.com/developing-today/code/releases/download}"

os="$(uname -s)"
arch="$(uname -m)"
[ "$os" = "Linux" ] && [ "$arch" = "x86_64" ] \
  || fail "the pinned fleet release ($tag) ships only $asset; this job is $os/$arch, so no fleet binary can be installed here — dispatched fleet commands need a Linux x86_64 runner today"

bin_dir="${FLEET_BIN_DIR:-${GITHUB_WORKSPACE:-$PWD}/.fleet/bin}"
mkdir -p "$bin_dir"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL -o "$tmp/$asset" "$base/$tag/$asset" \
  || fail "downloading the pinned fleet binary failed: $base/$tag/$asset"
curl -fsSL -o "$tmp/$asset.sha256" "$base/$tag/$asset.sha256" \
  || fail "downloading the pinned fleet checksum failed: $base/$tag/$asset.sha256"

# The published .sha256 names the asset file; verify inside the
# download directory so the recorded name resolves.
(cd "$tmp" && sha256sum -c "$asset.sha256") \
  || fail "checksum mismatch for $asset from release $tag; refusing to install an unverified fleet binary"

install -m 0755 "$tmp/$asset" "$bin_dir/fleet"

if [ -n "${GITHUB_PATH:-}" ]; then
  printf '%s\n' "$bin_dir" >>"$GITHUB_PATH"
fi

version="$("$bin_dir/fleet" --version 2>/dev/null || echo "unknown")"
echo "fleet binary installed from pinned release $tag ($asset, sha256 verified): $bin_dir/fleet ($version)"
