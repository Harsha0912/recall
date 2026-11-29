#!/usr/bin/env bash
# Removes Recall.app, its login item and the `recall` link. Keeps your
# recorded history unless you say otherwise. No sudo.
#
# Usage: scripts/uninstall.sh [--prefix DIR] [--bin-dir DIR]
#                             [--delete-data | --keep-data] [--dry-run]
#
#   --prefix DIR   Folder Recall.app was installed into. Default: ~/Applications.
#   --bin-dir DIR  Folder that holds the `recall` link. Default: ~/.local/bin.
#   --delete-data  Also delete the data folder and Recall's Keychain keys,
#                  without asking. This cannot be undone.
#   --keep-data    Keep them without asking.
#   --dry-run      Print what would happen and change nothing.
#
# Without --delete-data or --keep-data it asks in a terminal, and keeps the
# data when nobody can answer.
#
# Environment:
#   RECALL_DATA_DIR          The data folder. Default: ~/Recall.
#   RECALL_KEYCHAIN_SERVICE  The Keychain service whose keys to delete.
#                            Default: io.github.harsha0912.recall. Tests set
#                            it so they never delete the real keys.

set -euo pipefail

DEFAULT_SERVICE="io.github.harsha0912.recall"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

prefix="$HOME/Applications"
bin_dir="$HOME/.local/bin"
data_choice="ask"
dry_run=false

usage() {
    sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix) prefix="${2:?--prefix needs a folder}"; shift 2 ;;
        --bin-dir) bin_dir="${2:?--bin-dir needs a folder}"; shift 2 ;;
        --delete-data) data_choice="delete"; shift ;;
        --keep-data) data_choice="keep"; shift ;;
        --dry-run) dry_run=true; shift ;;
        -h | --help) usage; exit 0 ;;
        *) echo "error: unknown option $1" >&2; usage >&2; exit 2 ;;
    esac
done

# shellcheck source=scripts/lib/app-process.sh
source "$REPO/scripts/lib/app-process.sh"

# Runs a command, or only prints it with --dry-run.
run() {
    if [[ "$dry_run" == true ]]; then
        echo "    would run: $*"
    else
        "$@"
    fi
}

dest="$prefix/Recall.app"
link="$bin_dir/recall"
data_dir="${RECALL_DATA_DIR:-$HOME/Recall}"
service="${RECALL_KEYCHAIN_SERVICE:-$DEFAULT_SERVICE}"

if [[ -d "$dest" ]]; then
    if [[ -n "$(app_pids "$dest")" ]]; then
        if [[ "$dry_run" == true ]]; then
            echo "    would quit Recall running from $dest"
        else
            quit_app "$dest"
        fi
    fi

    # The login item belongs to this copy of the app, so remove it before
    # the app is gone. The bundled recall command can do that.
    echo "==> Turning off Start at login"
    if ! run "$dest/Contents/MacOS/recall" login-item disable; then
        echo "    Could not turn it off. Remove Recall in System Settings > General > Login Items."
    fi

    echo "==> Removing $dest"
    run rm -rf "$dest"
else
    echo "==> No Recall.app in $prefix"
fi

# Remove the link only if it points into the app we removed, so a recall
# command from somewhere else stays.
if [[ -L "$link" && "$(readlink "$link")" == "$dest/Contents/MacOS/recall" ]]; then
    echo "==> Removing $link"
    run rm -f "$link"
fi

if [[ "$data_choice" == "ask" ]]; then
    data_choice="keep"
    if [[ -t 0 && -e "$data_dir" ]]; then
        echo ""
        echo "Delete all recorded history in $data_dir and Recall's Keychain keys?"
        echo "This cannot be undone."
        read -r -p "Type yes to delete, anything else keeps it: " answer
        [[ "$answer" == "yes" ]] && data_choice="delete"
    fi
fi

if [[ "$data_choice" == "delete" ]]; then
    echo "==> Deleting $data_dir"
    run rm -rf "$data_dir"
    # With RECALL_DATA_DIR alone, the keys still belong to ~/Recall too,
    # because the app uses one Keychain service for every data folder.
    if [[ -n "${RECALL_DATA_DIR:-}" && -z "${RECALL_KEYCHAIN_SERVICE:-}" ]]; then
        echo "    Keeping the Keychain keys: RECALL_DATA_DIR is set, and the keys"
        echo "    also unlock ~/Recall. Set RECALL_KEYCHAIN_SERVICE to delete them."
    else
        for account in database-key media-key; do
            echo "==> Deleting Keychain item $service / $account"
            if [[ "$dry_run" == true ]]; then
                echo "    would run: security delete-generic-password -s $service -a $account"
            elif ! security delete-generic-password -s "$service" -a "$account" >/dev/null 2>&1; then
                echo "    (not found)"
            fi
        done
    fi
else
    echo "==> Keeping $data_dir and the Keychain keys"
    echo "    Delete them later with: scripts/uninstall.sh --delete-data"
fi

ours=" $(app_pids "$dest" | tr '\n' ' ') "
for pid in $(pgrep -f -- "Recall.app/Contents/MacOS/RecallApp( |$)" || true); do
    [[ "$ours" == *" $pid "* ]] && continue
    echo "Note: another Recall is still running (pid $pid). Quit it from its menu."
done

echo ""
echo "Done. macOS still remembers the permission switches for Recall. To clear"
echo "them too, run this yourself:"
echo "  tccutil reset All $DEFAULT_SERVICE"
