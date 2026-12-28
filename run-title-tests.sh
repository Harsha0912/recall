#!/bin/bash
set -u -o pipefail
[ "$(/usr/sbin/sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] || { echo "Only for cloud Macs."; exit 3; }
began=$(date +%s)
took() { echo "$1 AFTER $(($(date +%s) - began)) s"; }
build() { swift build --build-tests --disable-index-store -debug-info-format none > "$OUT/build.log" 2>&1 || { grep "error:" "$OUT/build.log" | sort -u | head -20; took "BUILD FAILED"; return 1; }; }
build || exit 4
took BUILT
if [ "$RUN" = 2 ]; then
    RUNNER_TEMP="$OUT" scripts/ci.sh main > "$OUT/main.log" 2>&1
    echo "MAIN TESTS exit $?"
    grep -E "Test run with|recorded an issue|error:" "$OUT/main.log" | sort -u | head -30
    took "MAIN TESTS"
    exit 0
fi
names="onlySpinnersAndDigitsMayChange|aFastSpinnerOrACountdownCostsNoPictures|growingDotsAndTurningLinesCostNoPictures|aSignThatMakesATitlePrivateNeverGetsIn|aSignInFrontDoesNotCoverAPrivateTitle|aTitleWithNewWordsEveryTimeStillCostsPictures|aWindowThatTurnsPrivateBetweenTwoSpinsNeverGetsIn"
round() {
    echo "ROUND $1"
    swift test --skip-build --filter "$names" > "$OUT/$1.log" 2>&1
    echo "exit $?"
    grep -E "Test (case|run)|Test [a-zA-Z]+\(.*(passed|failed)|recorded an issue" "$OUT/$1.log" | cut -c1-300 | head -60
    took "ROUND $1"
}
round as-written
gate=Sources/RecallScreen/CaptureGate.swift
/usr/bin/python3 - "$gate" <<'P' || exit 5
import sys
text = open(sys.argv[1]).read()
rule = """            } else if exclusions.exclusionReason(
                bundleID: "",
                windowTitle: window.title,
                url: nil
            ) != nil {
"""
assert text.count(rule) == 1
open(sys.argv[1], "w").write(text.replace(rule, "            } else if window.frame.isNull {\n"))
P
git diff --stat
build && round without-the-title-search
git checkout -q -- "$gate"
git fetch -q --depth 1 https://github.com/Harsha0912/recall.git 2da52445ce59d727c41d16c04ffdb52e7f46e7c1 && git checkout -q 2da52445ce59d727c41d16c04ffdb52e7f46e7c1 -- Sources/RecallScreen/ChangingTitle.swift || exit 6
git diff --cached --stat
build && round old-title-rule
took DONE
