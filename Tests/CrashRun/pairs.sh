#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
zips=$1 keep=$2 pairs=$3; here=$(cd "$(dirname "$0")" && pwd); work=/private/tmp/recallcrash other=/private/tmp/recallcrash-old
old=80f8e484ef19594268bcf0a9e21953d70815f22b new=baec52ab5a33b99f9e9fe5bf044d4735ba04bc19
mkdir -p "$keep" "$work" "$other"; export RECALL_CLOUD_JOB=1
ditto -x -k "$zips/new/Recall-test-only.zip" "$work" && ditto -x -k "$zips/old/Recall-test-only.zip" "$other" || exit 5
[ "$(cat "$work/commit.txt")" = "$new" ] && [ "$(cat "$other/commit.txt")" = "$old" ] || { echo "STOPPED: another commit"; exit 6; }
for app in "$work" "$other"; do
  /usr/bin/codesign --verify --deep --strict "$app/app/build/Recall.app" || exit 7
  echo "APP $(cat "$app/commit.txt") PROGRAM $(shasum -a 256 "$app/app/build/Recall.app/Contents/MacOS/RecallApp" | cut -c1-16)"
done
access=$("$work/work" access); echo "$access"
case $access in "ACCESS accessibility true screen true post true"*) ;; *) echo "STOPPED: the test helpers have no access"; exit 9 ;; esac
CRASH_PAIRS=$pairs CRASH_OLD="$other/app/build/Recall.app" /usr/bin/python3 -B "$here/crash.py" "$work" "$work/app/build/Recall.app" "$new" fresh 60 2>&1 | tee "$keep/pairs.log" | grep --line-buffered -E "^(PROVED|STOPPED|HEALTH|ROUND|PROBLEM|HISTORY|PAIRS|OUT OF|SETUP|THIS MAC)" | cut -c1-220
code=${PIPESTATUS[0]}
grep -q "^PAIRS FINISHED" "$keep/pairs.log" || { echo "IT STOPPED EARLY"; [ "$code" != 0 ] || code=8; }
exit "$code"
