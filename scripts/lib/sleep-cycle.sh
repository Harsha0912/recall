cycle_root() {
    printf '%s\n' /private/tmp
}

fresh_cycle_directory() {
    local path="${1%/}" root leaf
    root="$(cycle_root)" || return 1
    leaf="${path##*/}"
    [[ "$path" == "$root/$leaf" && "$leaf" =~ ^recall-cycle-[a-zA-Z0-9_-]+$ ]] || return 1
    [[ ! -L "$root" && -d "$root" ]] || return 1
    mkdir -m 700 "$path" || return 1
    printf '%s\n' "$path"
}

write_cycle_settings() {
    local path="$RECALL_DATA_DIR/config.json"
    local settings='{"hotKeys":{"pause":"","callMode":"","search":"","context":""},"server":{"enabled":false,"port":3949}}'
    [[ ! -e "$path" && ! -L "$path" ]] || return 1
    printf '%s\n' "$settings" >"$path" || return 1
    "$recall" config show >/dev/null 2>&1 || return 1
    [[ -f "$path" && ! -L "$path" && "$(<"$path")" == "$settings" ]]
}

expect() {
    local step="$1" key="$2" pattern="$3" value
    if value="$(field "$key")" && [[ "$value" == $pattern ]]; then
        report PASS "$step: $key"
    else
        report FAIL "$step: $key"
    fi
}

check_cycle_status() {
    local status
    if status="$("$recall" status 2>/dev/null)" &&
        [[ $'\n'"$status" == *$'\n  Last transition: display-wake (simulated)'* ]]; then
        report PASS "recall status shows the last transition"
    else
        report FAIL "recall status shows the last transition"
    fi
}

cycle_counts() {
    local from="$1" to="$2" rows db="$RECALL_DATA_DIR/recall.db"
    local pattern='^moments (0|[1-9][0-9]*), frames (0|[1-9][0-9]*), audio clips (0|[1-9][0-9]*)$'
    [[ -f "$db" && -s "$db" && ! -L "$db" ]] || return 1
    rows="$("${recall:?}" debug rows --from "$from" --to "$to" 2>/dev/null)" || return 1
    [[ -f "$db" && -s "$db" && ! -L "$db" ]] || return 1
    [[ "$rows" =~ $pattern ]] || return 1
    printf '%s %s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
}

check_lock_interval() {
    local before locked after moments_before frames_before audio_before moments_after frames_after audio_after
    if [[ ! ( "$1" < "$2" && "$2" < "$3" && "$3" < "$4" && "$4" < "$5" && "$5" < "$6" ) ]]; then
        report FAIL "invalid or overlapping control and lock intervals"
        return 1
    fi
    if ! before="$(cycle_counts "$1" "$2")" ||
        ! locked="$(cycle_counts "$3" "$4")" ||
        ! after="$(cycle_counts "$5" "$6")"; then
        report FAIL "missing storage or invalid row query"
        return 1
    fi
    if [[ "$locked" != '0 0 0' ]]; then
        report FAIL "rows inside locked interval (moments frames clips)" "$locked"
        return 1
    fi
    read -r moments_before frames_before audio_before <<< "$before"
    read -r moments_after frames_after audio_after <<< "$after"
    if (( moments_before == 0 || moments_after == 0 )); then
        report FAIL "missing screen control before or after lock"
        return 1
    fi
    report PASS "screen moments before and after lock, none while locked"
    if (( frames_before > 0 && frames_after > 0 )); then
        report PASS "frames before and after lock, none while locked"
    else
        echo "SKIP  frames not measured on both sides of lock"
    fi
    if (( audio_before > 0 && audio_after > 0 )); then
        report PASS "audio clips before and after lock, none while locked"
    else
        echo "SKIP  audio clips not measured on both sides of lock"
    fi
}

cycle_child_running() {
    [[ "$1" =~ ^[1-9][0-9]*$ && "$(jobs -pr)" == "$1" ]]
}

cycle_child_ready() {
    cycle_child_running "$1" && [[ "$(field pid)" == "$1" ]]
}

stop_app() {
    [[ -n "$app_pid" ]] || return 0
    local pid="$app_pid" quit_requested=""
    app_pid=""
    if cycle_child_ready "$pid"; then
        "$recall" pause >/dev/null 2>&1 || report FAIL "pause before shutdown"
        sleep 2
        if cycle_child_ready "$pid"; then
            quit_requested=yes
            "$recall" quit >/dev/null 2>&1 || report FAIL "quit request"
        else
            report FAIL "test process identity changed before quit"
        fi
    else
        report FAIL "test process identity unavailable at shutdown"
    fi
    if cycle_child_running "$pid"; then
        report FAIL "test child still running, requesting termination"
        kill -TERM "$pid" 2>/dev/null || true
        return
    fi
    if [[ -n "${quit_requested:-}" ]]; then
        wait "$pid" || report FAIL "test process exited with an error"
    fi
}
