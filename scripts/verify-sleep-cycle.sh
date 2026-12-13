#!/bin/bash
set -uo pipefail
shopt -s extglob

usage() {
    echo "usage: $0 <path to Recall.app> <throwaway data folder> <Keychain service suffix>" >&2
    exit 2
}

[[ $# -eq 3 ]] || usage
app="${1%/}"
data_dir="$2"
suffix="$3"

[[ -x "$app/Contents/MacOS/RecallApp" && -x "$app/Contents/MacOS/recall" ]] || {
    echo "No RecallApp and recall inside $app" >&2
    exit 2
}
[[ "$suffix" =~ ^[A-Za-z0-9.-]+$ ]] || {
    echo "The Keychain suffix may only use letters, digits, dots and dashes." >&2
    exit 2
}
mkdir -p "$data_dir"
data_dir="$(cd "$data_dir" && pwd -P)"
home="$(cd ~ && pwd -P)"
if [[ "$data_dir" == "$home/Recall" || "$data_dir" == "$home/Library/Application Support/Recall" ]]
then
    echo "Refusing to run on Recall's own data folder. Pass a throwaway folder." >&2
    exit 2
fi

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

stop_app() {
    if [[ -n "$app_pid" ]] && kill -0 "$app_pid" 2>/dev/null; then
        kill -TERM "$app_pid"
        for _ in $(seq 1 100); do
            kill -0 "$app_pid" 2>/dev/null || break
            sleep 0.2
        done
        kill -0 "$app_pid" 2>/dev/null && kill -KILL "$app_pid"
    fi
}
trap stop_app EXIT

now_utc() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

printf '%s\n' '{"skipped":["accessibility","screenRecording","microphone"]}' \
    >"$data_dir/onboarding.json"
chmod 600 "$data_dir/onboarding.json"
if resumed="$("$recall" resume 2>&1)"; then
    report PASS "setup marked done and recording resumed in $data_dir"
else
    report FAIL "setup marked done and recording resumed in $data_dir" "$resumed"
    exit 1
fi

"$app/Contents/MacOS/RecallApp" >"$data_dir/verify-app.log" 2>&1 &
app_pid=$!

ready=no
for _ in $(seq 1 150); do
    if [[ -f "$status_file" ]] && [[ "$(field pid)" == "$app_pid" ]] && [[ -n "$(field lifecycle.subsystems.capture)" ]]; then
        ready=yes
        break
    fi
    sleep 0.4
done
if [[ "$ready" == yes ]]; then
    report PASS "app started and wrote lifecycle status"
else
    report FAIL "app started and wrote lifecycle status" "no status from pid $app_pid within 60 s"
    exit 1
fi

for _ in $(seq 1 75); do
    [[ "$(field lifecycle.subsystems.capture)" == recording ]] && break
    sleep 0.4
done

expect() {
    local step="$1" key="$2" pattern="$3" value
    value="$(field "$key")"
    if [[ "$value" == $pattern ]]; then
        report PASS "$step: $key is $value"
    else
        report FAIL "$step: $key" "expected $pattern, got ${value:-nothing}"
    fi
}

simulate() {
    local transition="$1" output
    if output="$("$recall" debug simulate "$transition" 2>&1)"; then
        report PASS "simulate $transition"
    else
        report FAIL "simulate $transition" "$output"
    fi
}

expect_awake() {
    expect "$1" lifecycle.subsystems.capture recording
    expect "$1" lifecycle.subsystems.video "@(recording|off)"
    expect "$1" lifecycle.subsystems.audio "mic on*"
    expect "$1" lifecycle.subsystems.indexer running
}

expect_awake "start"

refusal="$(env -u RECALL_TEST_HOOKS "$recall" debug simulate sleep 2>&1)"
if [[ $? -ne 0 && "$refusal" == *"test hooks are off"* ]]; then
    report PASS "simulate without RECALL_TEST_HOOKS is refused"
else
    report FAIL "simulate without RECALL_TEST_HOOKS is refused" "$refusal"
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

rows="$("$recall" debug rows --from "$locked_from" --to "$locked_to" 2>&1)"
if [[ "$rows" == "moments 0, frames 0, audio clips 0" ]]; then
    report PASS "no rows stamped inside the locked interval $locked_from to $locked_to"
else
    report FAIL "no rows stamped inside the locked interval $locked_from to $locked_to" "$rows"
fi

simulate display-sleep
expect "after display sleep" lifecycle.subsystems.capture "away (display asleep)"
expect "after display sleep" lifecycle.subsystems.video "away (display asleep)"
expect "after display sleep" lifecycle.subsystems.audio "mic on*"
expect "after display sleep" lifecycle.subsystems.indexer running
simulate display-wake
expect_awake "after display wake"

"$recall" status >"$data_dir/verify-status.txt" 2>&1
if grep -q "Last transition: display-wake (simulated)" "$data_dir/verify-status.txt"; then
    report PASS "recall status shows the last transition"
else
    report FAIL "recall status shows the last transition" "see $data_dir/verify-status.txt"
fi

stop_app
app_pid=""

if [[ $failures -eq 0 ]]; then
    echo "PASS  all steps"
    exit 0
fi
echo "FAIL  $failures step(s) failed"
exit 1
