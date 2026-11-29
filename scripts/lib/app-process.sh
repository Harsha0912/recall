# shellcheck shell=bash
# Helpers shared by install.sh and uninstall.sh to find, quit and open the
# copy of Recall.app at one exact path. Source it; do not run it.
#
# Everything works by path and process ID, never by bundle ID, so a Recall
# running from another folder (for example build/Recall.app) is left alone.

# Prints a regular expression that matches the app's binary in `ps` output.
# macOS may report a path under /var as /private/var, so both match.
app_binary_pattern() {
    local app="$1" folder physical escaped
    folder="$(cd "$(dirname "$app")" 2>/dev/null && pwd -P)" || folder="$(dirname "$app")"
    physical="$folder/$(basename "$app")/Contents/MacOS/RecallApp"
    physical="${physical#/private}"
    # Escape the characters that mean something in an extended regex.
    # shellcheck disable=SC2016 # the $ is a regex character, not a variable
    escaped="$(printf '%s' "$physical" | sed 's/[][\.*^$()+?{}|]/\\&/g')"
    printf '^(/private)?%s( |$)' "$escaped"
}

# Prints the process IDs of the Recall.app at this path, one per line.
app_pids() {
    pgrep -f -- "$(app_binary_pattern "$1")" || true
}

# Quits the Recall.app at this path the way its Quit menu item does, so it
# finishes the files it is writing. Falls back to SIGTERM after 15 seconds.
quit_app() {
    local app="$1" pid waited
    for pid in $(app_pids "$app"); do
        echo "==> Quitting Recall (pid $pid)"
        # NSRunningApplication.terminate asks this one process to quit, like
        # choosing Quit from its menu.
        osascript -l JavaScript -e "ObjC.import('AppKit');
            \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).terminate" \
            >/dev/null 2>&1 || true
        waited=0
        while kill -0 "$pid" 2>/dev/null && [[ $waited -lt 15 ]]; do
            sleep 1
            waited=$((waited + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            echo "    Recall did not quit in 15 seconds; sending SIGTERM."
            kill -TERM "$pid" 2>/dev/null || true
        fi
    done
}

# Opens the Recall.app at this path as a new process. Passes RECALL_DATA_DIR
# and RECALL_KEYCHAIN_SERVICE on when they are set, because `open` does not
# hand the shell's environment to the app.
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
