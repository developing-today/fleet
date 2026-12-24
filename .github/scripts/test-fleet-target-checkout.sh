#!/usr/bin/env bash
# Functional coverage for fleet-target-checkout.sh (code#16766): the
# scripted fleet-command target checkout must succeed for branch, tag,
# SHA, and default refs against a local remote, and a failed fetch must
# surface git's own error text instead of swallowing it the way
# actions/checkout did.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
checkout="$here/fleet-target-checkout.sh"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export RUNNER_TEMP="$work/runner-temp"
mkdir -p "$RUNNER_TEMP"
export FLEET_CHECKOUT_ATTEMPTS=2
export FLEET_CHECKOUT_DELAY=0

# Build a local "remote": a seed repo with a branch and a tag, cloned
# bare. The checkout script fetches from it via FLEET_CHECKOUT_REMOTE_URL.
seed="$work/seed"
git init -q -b main "$seed"
git -C "$seed" config user.email test@example.invalid
git -C "$seed" config user.name "Checkout Test"
echo "hello from main" >"$seed/file.txt"
git -C "$seed" add file.txt
git -C "$seed" commit -qm "main commit"
git -C "$seed" checkout -qb feature/example
echo "hello from feature" >"$seed/file.txt"
git -C "$seed" commit -qam "feature commit"
feature_sha="$(git -C "$seed" rev-parse HEAD)"
git -C "$seed" checkout -q main
git -C "$seed" tag release-1.2
main_sha="$(git -C "$seed" rev-parse HEAD)"
remote="$work/remote.git"
git clone -q --bare "$seed" "$remote"

run_checkout() {
  # $1 = ref, $2 = case name; runs in a fresh cwd $work/<case> and
  # checks out into its target/ subdirectory.
  local ref="$1" case_name="$2"
  mkdir -p "$work/$case_name"
  (
    cd "$work/$case_name"
    TARGET_REPO="fleet-test/checkout" \
      TARGET_REF="$ref" \
      TARGET_DIR="target" \
      CHECKOUT_TOKEN="" \
      FLEET_CHECKOUT_REMOTE_URL="$remote" \
      bash "$checkout"
  )
}

# Branch ref: content and HEAD match the branch tip.
run_checkout "feature/example" branch >"$work/branch.out" 2>&1 ||
  fail "branch checkout failed: $(cat "$work/branch.out")"
[ "$(cat "$work/branch/target/file.txt")" = "hello from feature" ] ||
  fail "branch checkout produced wrong content"
[ "$(git -C "$work/branch/target" rev-parse HEAD)" = "$feature_sha" ] ||
  fail "branch checkout produced wrong HEAD"

# Tag ref.
run_checkout "release-1.2" tag >"$work/tag.out" 2>&1 ||
  fail "tag checkout failed: $(cat "$work/tag.out")"
[ "$(git -C "$work/tag/target" rev-parse HEAD)" = "$main_sha" ] ||
  fail "tag checkout produced wrong HEAD"

# Raw SHA.
run_checkout "$feature_sha" sha >"$work/sha.out" 2>&1 ||
  fail "SHA checkout failed: $(cat "$work/sha.out")"
[ "$(git -C "$work/sha/target" rev-parse HEAD)" = "$feature_sha" ] ||
  fail "SHA checkout produced wrong HEAD"

# Blank ref: the remote's default branch (main).
run_checkout "" default >"$work/default.out" 2>&1 ||
  fail "default checkout failed: $(cat "$work/default.out")"
[ "$(git -C "$work/default/target" rev-parse HEAD)" = "$main_sha" ] ||
  fail "default checkout produced wrong HEAD"

# Missing ref: the fetch fails AND git's own error text is surfaced in
# the step output (the code#16766 diagnosability requirement).
if run_checkout "no/such-branch" missing >"$work/missing.out" 2>&1; then
  fail "checkout of a missing ref succeeded"
fi
grep -q "couldn't find remote ref" "$work/missing.out" ||
  fail "missing-ref failure did not surface git's error text: $(cat "$work/missing.out")"
grep -q "Fleet target checkout fetch failed" "$work/missing.out" ||
  fail "missing-ref failure did not carry the explicit checkout failure marker"

# Contract violations are refused before anything is fetched.
if TARGET_REPO="not-a-repo" TARGET_REF="" TARGET_DIR="target" CHECKOUT_TOKEN="" \
  FLEET_CHECKOUT_REMOTE_URL="$remote" bash "$checkout" >"$work/bad.out" 2>&1; then
  fail "checkout accepted a malformed TARGET_REPO"
fi
if TARGET_REPO="fleet-test/checkout" TARGET_REF="" TARGET_DIR="../escape" CHECKOUT_TOKEN="" \
  FLEET_CHECKOUT_REMOTE_URL="$remote" bash "$checkout" >"$work/escape.out" 2>&1; then
  fail "checkout accepted a TARGET_DIR escaping the workspace"
fi

mkdir -p "$work/abs-target"
printf 'marker\n' >"$work/abs-target/marker"
if TARGET_REPO="fleet-test/checkout" TARGET_REF="" TARGET_DIR="$work/abs-target" CHECKOUT_TOKEN="" \
  FLEET_CHECKOUT_REMOTE_URL="$remote" bash "$checkout" >"$work/abs.out" 2>&1; then
  fail "checkout accepted an absolute TARGET_DIR"
fi
[ -f "$work/abs-target/marker" ] ||
  fail "absolute TARGET_DIR was removed before being refused"

echo "PASS: fleet-target-checkout checks out branch/tag/SHA/default refs and surfaces fetch errors"
