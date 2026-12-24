#!/usr/bin/env bash
# Regression test for the sync-forks failure classification
# (developing-today/code#16626).
#
# The merge-upstream API returns the same generic "There was a
# problem updating the branch" message for every refusal class,
# which is how 65 of 66 failures in the 2026-11-28 run hid one
# shared cause (classic-PAT refusal of deltas touching
# .github/workflows/). The workflow must therefore classify every
# failed fork via the compare API and record the class plus its
# follow-up path on the failure list — the list that lands in the
# job summary and the filed todo issue. If the classification
# wiring is removed, the failure list regresses to raw generic
# messages and the classes become invisible again.
set -euo pipefail
cd "$(dirname "$0")"
f=sync-forks.yml

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

grep -Fq "classify_fork()" "$f" ||
  fail "classify_fork must be defined in sync-forks.yml (#16626)"

grep -Fq 'compare/$BRANCH...${UPSTREAM%%/*}:$BRANCH' "$f" ||
  fail "classification must compare fork main against upstream main via the compare API (#16626)"

grep -Fq "class: \$cls" "$f" ||
  fail "failure-list lines must carry the derived class (\"class: \$cls\") (#16626)"

for cls in diverged workflow-delta unclassified; do
  grep -Fq "$cls" "$f" ||
    fail "failure class '$cls' must appear in sync-forks.yml (#16626)"
done

grep -Fq "follow-up:" "$f" ||
  fail "each class must record its follow-up path (#16626)"

# A fork that already contains upstream main (compare ahead=0:
# identical or local commits on top) has nothing to sync, so a
# merge-upstream refusal there must count as already-current, not
# as a failure (developing-today/code#30500/#30501: 24 identical
# forks plus one 42-ahead fork filed as sync failures).
grep -Fq '[ "$ahead" -eq 0 ]' "$f" ||
  fail "classification must treat compare ahead=0 as already-current (#30500)"

grep -Fq "current — fork already contains upstream main" "$f" ||
  fail "the already-current class must be named in sync-forks.yml (#30500)"

grep -Fq 'CURRENT  $fork (merge-upstream refused' "$f" ||
  fail "already-current forks must land on the current list, not the failure list (#30500)"

echo "sync-forks.test.sh: ok"
