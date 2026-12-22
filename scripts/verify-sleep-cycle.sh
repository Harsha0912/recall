#!/bin/bash
set -uo pipefail
shopt -s extglob

usage() {
    echo "usage: verify-sleep-cycle.sh <path to Recall.app> /private/tmp/recall-cycle-<unique-id> <Keychain service suffix>" >&2
    exit 2
}

[[ $# -eq 3 ]] || usage
app="${1%/}"
data_dir="$2"
suffix="$3"

[[ -x "$app/Contents/MacOS/RecallApp" && -x "$app/Contents/MacOS/recall" ]] || {
    echo "Test bundle executables missing" >&2
    exit 2
}
[[ "$suffix" =~ ^[A-Za-z0-9.-]+$ ]] || {
    echo "The Keychain suffix may only use letters, digits, dots and dashes." >&2
    exit 2
}
umask 077
source "$(dirname "$0")/lib/sleep-cycle.sh" || exit 2
data_dir="$(fresh_cycle_directory "$data_dir" 2>/dev/null)" || {
    echo "Use a fresh /private/tmp/recall-cycle-<unique-id> folder." >&2
    exit 2
}

export RECALL_DATA_DIR="$data_dir"
export RECALL_KEYCHAIN_SERVICE="io.github.harsha0912.recall.$suffix"
export RECALL_TEST_HOOKS=1
recall="$app/Contents/MacOS/recall"
status_file="$data_dir/app-status.json"
failures=0
app_pid=""

report() {
    local result="$1" step="$2" detail="${3:-}"
    if [[ "$result" == PASS ]]; then
        echo "PASS  $step"
    else
        echo "FAIL  $step${detail:+: $detail}"
        failures=$((failures + 1))
    fi
}

field() {
    plutil -extract "$1" raw -o - "$status_file" 2>/dev/null
}

trap stop_app EXIT
trap 'exit 1' INT TERM HUP

now_utc() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

if ! write_cycle_settings 2>/dev/null; then
    report FAIL "isolated test settings"
    exit 1
fi
printf '%s\n' '{"skipped":["accessibility","screenRecording","microphone"]}' \
    >"$data_dir/onboarding.json" || exit 1
printf '%s\n' '{"paused":true,"visualRecordEnabled":true}' >"$data_dir/control.json" || exit 1
if "$recall" resume >/dev/null 2>&1; then
    report PASS "setup marked done and recording resumed"
else
    report FAIL "setup marked done and recording resumed"
    exit 1
fi

"$app/Contents/MacOS/RecallApp" >/dev/null 2>&1 &
app_pid=$!

ready=no
for _ in $(seq 1 150); do
    if [[ -f "$status_file" ]] && cycle_child_ready "$app_pid" && [[ -n "$(field lifecycle.subsystems.capture)" ]]; then
        ready=yes
        break
    fi
    sleep 0.4
done
if [[ "$ready" == yes ]]; then
    report PASS "app started and wrote lifecycle status"
else
    report FAIL "app started and wrote lifecycle status"
    exit 1
fi

for _ in $(seq 1 75); do
    [[ "$(field lifecycle.subsystems.capture)" == recording ]] && break
    sleep 0.4
done

require_test_child() {
    if ! cycle_child_ready "$app_pid"; then
        report FAIL "test process identity changed"
        exit 1
    fi
}

simulate() {
    local transition="$1"
    require_test_child
    if "$recall" debug simulate "$transition" >/dev/null 2>&1; then
        report PASS "simulate $transition"
    else
        report FAIL "simulate $transition"
    fi
}

expect_awake() {
    expect "$1" lifecycle.subsystems.capture recording
    expect "$1" lifecycle.subsystems.video "@(recording|off)"
    expect "$1" lifecycle.subsystems.audio "mic on*"
    expect "$1" lifecycle.subsystems.indexer running
}

expect_awake "start"

require_test_child
refusal="$(env -u RECALL_TEST_HOOKS "$recall" debug simulate sleep 2>&1)"
if [[ $? -ne 0 && "$refusal" == *"test hooks are off"* ]]; then
    report PASS "simulate without RECALL_TEST_HOOKS is refused"
else
    report FAIL "simulate without RECALL_TEST_HOOKS is refused"
fi
expect "refused simulation changed nothing" lifecycle.asleep false

simulate sleep
expect "after sleep" lifecycle.lastTransition sleep
for key in capture video audio indexer; do
    expect "after sleep" "lifecycle.subsystems.$key" asleep
done

simulate sleep
expect "second sleep" lifecycle.outcome "ignored: already asleep"

simulate wake
expect "after wake" lifecycle.outcome handled
expect_awake "after wake"

simulate wake
expect "second wake" lifecycle.outcome "ignored: already awake"

[[ $failures -eq 0 ]] || exit 1
echo "Show changing synthetic screen text for the pre-lock control."
before_from="$(now_utc)"
sleep 20
before_to="$(now_utc)"
simulate lock
sleep 1
locked_from="$(now_utc)"
expect "after lock" lifecycle.subsystems.capture "away (screen locked (simulated))"
expect "after lock" lifecycle.subsystems.indexer "away (screen locked (simulated))"

simulate sleep
simulate wake
expect "wake while locked" lifecycle.subsystems.capture "away (screen locked (simulated))"
expect "wake while locked" lifecycle.subsystems.video "away (screen locked (simulated))"

sleep 20
locked_to="$(now_utc)"
simulate unlock
expect_awake "after unlock"

[[ $failures -eq 0 ]] || exit 1
echo "Show changing synthetic screen text for the post-lock control."
sleep 1
after_from="$(now_utc)"
sleep 20
after_to="$(now_utc)"
require_test_child
check_lock_interval "$before_from" "$before_to" "$locked_from" "$locked_to" "$after_from" "$after_to" || exit 1

simulate display-sleep
expect "after display sleep" lifecycle.subsystems.capture "away (display asleep)"
expect "after display sleep" lifecycle.subsystems.video "away (display asleep)"
expect "after display sleep" lifecycle.subsystems.audio "mic on*"
expect "after display sleep" lifecycle.subsystems.indexer running
simulate display-wake
expect_awake "after display wake"

require_test_child
check_cycle_status

stop_app

if [[ $failures -eq 0 ]]; then
    echo "PASS  measured steps"
    exit 0
fi
echo "FAIL  $failures step(s) failed"
exit 1
