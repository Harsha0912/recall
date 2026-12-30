# shellcheck shell=bash

app_binary_pattern() {
    local app="$1" binary="${2:-RecallApp}" folder physical escaped
    folder="$(cd "$(dirname "$app")" 2>/dev/null && pwd -P)" || folder="$(dirname "$app")"
    physical="$folder/$(basename "$app")/Contents/MacOS/$binary"
    physical="${physical#/private}"
    # shellcheck disable=SC2016
    escaped="$(printf '%s' "$physical" | sed 's/[][\.*^$()+?{}|]/\\&/g')"
    printf '^(/private)?%s( |$)' "$escaped"
}

app_pids() {
    pgrep -f -- "$(app_binary_pattern "$1" "${2:-RecallApp}")" || true
}

find_recall() {
    local status=0
    recall_pids="$(pgrep -f -- "$(app_binary_pattern "$1" "${2:-RecallApp}")")" || status=$?
    [[ $status -le 1 ]]
}

is_still_recall() {
    local app="$1" pid="$2" binary="${3:-RecallApp}"
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" != 1 ]] || return 1
    find_recall "$app" "$binary" || return 2
    [[ $'\n'"$recall_pids"$'\n' == *$'\n'"$pid"$'\n'* ]]
}

signal_recall() {
    local status=0
    is_still_recall "$@" || status=$?
    if [[ $status -eq 0 ]]; then
        kill -TERM "$2" 2>/dev/null || true
    fi
    [[ $status -ne 2 ]]
}

quit_app() {
    local app="$1" pid status waited
    find_recall "$app" || return 1
    for pid in $recall_pids; do
        echo "==> Quitting Recall (pid $pid)" || return 1
        status=0
        is_still_recall "$app" "$pid" || status=$?
        [[ $status -ne 2 ]] || return 1
        [[ $status -eq 0 ]] || continue
        osascript -l JavaScript -e "ObjC.import('AppKit');
            \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).terminate" \
            >/dev/null 2>&1 || true
        waited=0
        while [[ $waited -lt 35 && $status -ne 1 ]]; do
            sleep 1 || return 1
            waited=$((waited + 1))
            status=0
            is_still_recall "$app" "$pid" || status=$?
        done
        [[ $status -ne 2 ]] || return 1
        if [[ $status -eq 0 ]]; then
            echo "    Recall did not quit in 35 seconds; sending SIGTERM." || return 1
            signal_recall "$app" "$pid" || return 1
        fi
    done
}

open_app() {
    local app="$1"
    local args=(-n "$app")
    local name
    for name in RECALL_DATA_DIR RECALL_KEYCHAIN_SERVICE; do
        if [[ -n "${!name:-}" ]]; then
            args+=(--env "$name=${!name}")
        fi
    done
    open "${args[@]}"
}
