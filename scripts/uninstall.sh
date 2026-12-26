#!/usr/bin/env bash

set -euo pipefail

DEFAULT_SERVICE="io.github.harsha0912.recall"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

prefix="$HOME/Applications"
bin_dir="$HOME/.local/bin"
data_choice="ask"
dry_run=false

usage() {
    cat <<'USAGE'
Removes Recall.app, its login item and the `recall` link. Keeps your
recorded history unless you say otherwise. No sudo.

Usage: scripts/uninstall.sh [--prefix DIR] [--bin-dir DIR]
                            [--delete-data | --keep-data] [--dry-run]

  --prefix DIR   Folder Recall.app was installed into. Default: ~/Applications.
  --bin-dir DIR  Folder that holds the `recall` link. Default: ~/.local/bin.
  --delete-data  Also delete the data folder and Recall's Keychain keys,
                 without asking. This cannot be undone.
  --keep-data    Keep them without asking.
  --dry-run      Print what would happen. Asks nothing and changes nothing.
  -h, --help     Show this text.

Without --delete-data or --keep-data it asks in a terminal, and keeps the
data when nobody can answer.

Environment:
  RECALL_DATA_DIR          The data folder. Default: ~/Library/Application Support/Recall,
                           or ~/Recall if it holds an older history.
  RECALL_KEYCHAIN_SERVICE  The Keychain service whose keys to delete.
                           Default: io.github.harsha0912.recall.
USAGE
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

run() {
    if [[ "$dry_run" == true ]]; then
        echo "    would run: $*"
    else
        "$@"
    fi
}

holds_home() {
    local folder home
    folder="$(CDPATH='' cd -- "$1" 2>/dev/null && pwd -P)" || return 1
    home="$(CDPATH='' cd -- "$HOME" && pwd -P)"
    [[ "$folder" == "/" || "$home/" == "$folder/"* ]]
}

told_about_drive=false
tell_about_drive() {
    [[ "$told_about_drive" == false ]] || return 0
    told_about_drive=true
    local stays=false
    if [[ -e "$data_dir/google-drive-on" || -e "$data_dir/google-drive-kept" ]]; then
        stays=true
        echo "==> Copies of older video and audio may stay on Google Drive."
    fi
    if [[ -e "$data_dir/full-backup.json" ]]; then
        stays=true
        echo "==> The copy that Back Up Everything keeps on Google Drive stays there."
        if [[ "$data_choice" == "delete" ]]; then
            echo "    Without this history, Recall can't remove it for you."
        else
            echo "    To have Recall remove it, keep the history for now, install Recall again,"
            echo "    turn the backup off in its Settings and wait until it's off."
        fi
    fi
    if [[ -e "$data_dir/full-backup-source.json" || -e "$data_dir/full-backup-left" ]]; then
        stays=true
        echo "==> An earlier full backup may stay on Google Drive."
    fi
    [[ "$stays" == true ]] || return 0
    echo "    To delete that yourself, open Google Drive in a browser with the Google account you"
    echo "    used. Choose Settings, then Manage apps. Find Recall there, or your own Google"
    echo "    project if you built Recall with one. Choose Options, then Delete hidden app data."
    echo "    That deletes everything Recall keeps in that account: video, audio and full"
    echo "    backups, also from your other Macs."
}

dest="$prefix/Recall.app"
link="$bin_dir/recall"
custom_data_dir="${RECALL_DATA_DIR:-}"
if [[ -z "${custom_data_dir//[[:space:]]/}" ]]; then
    custom_data_dir=""
    data_dir="$HOME/Library/Application Support/Recall"
    if [[ ! -e "$data_dir/recall.db" && -f "$HOME/Recall/recall.db" && ! -e "$HOME/Recall/.git" ]]; then
        data_dir="$HOME/Recall"
    fi
elif [[ "$custom_data_dir" == \~ || "$custom_data_dir" == \~/* ]]; then
    data_dir="$HOME${custom_data_dir#\~}"
else
    data_dir="$custom_data_dir"
fi
service="${RECALL_KEYCHAIN_SERVICE:-$DEFAULT_SERVICE}"

if [[ -d "$dest" ]]; then
    if [[ -n "$(app_pids "$dest")" ]]; then
        if [[ "$dry_run" == true ]]; then
            echo "    would quit Recall running from $dest"
        else
            quit_app "$dest"
        fi
    fi

    for pid in $(app_pids "$dest" recall); do
        echo "==> Stopping recall (pid $pid), started by an assistant or \`recall server\`"
        run kill -TERM "$pid" 2>/dev/null || true
    done

    echo "==> Turning off Start at login"
    if ! run "$dest/Contents/MacOS/recall" login-item disable; then
        echo "    Could not turn it off. Remove Recall in System Settings > General > Login Items."
    fi

    echo "==> Removing $dest"
    run rm -rf "$dest"
else
    echo "==> No Recall.app in $prefix"
fi

if [[ -L "$link" && "$(readlink "$link")" == "$dest/Contents/MacOS/recall" ]]; then
    echo "==> Removing $link"
    run rm -f "$link"
fi

if [[ "$data_choice" == "ask" ]]; then
    data_choice="keep"
    if [[ "$dry_run" == true ]]; then
        echo "==> Would ask whether to delete $data_dir and the Keychain keys"
    elif [[ -t 0 && -e "$data_dir" ]]; then
        echo ""
        tell_about_drive
        echo "Delete all recorded history in $data_dir and Recall's Keychain keys?"
        echo "This cannot be undone."
        read -r -p "Type yes to delete, anything else keeps it: " answer
        [[ "$answer" == "yes" ]] && data_choice="delete"
    fi
fi

if [[ "$data_choice" == "delete" ]] && holds_home "$data_dir"; then
    echo "error: $data_dir holds your home folder, so it was not deleted." >&2
    echo "       Set RECALL_DATA_DIR to Recall's own folder and run this again." >&2
    exit 1
fi
if [[ "$data_choice" == "delete" && -e "$data_dir/.git" ]]; then
    echo "error: $data_dir is a git checkout, so it was not deleted." >&2
    echo "       Set RECALL_DATA_DIR to Recall's own folder and run this again." >&2
    exit 1
fi

tell_about_drive

if [[ "$data_choice" == "delete" ]]; then
    echo "==> Deleting $data_dir"
    run rm -rf "$data_dir"
    if [[ -n "$custom_data_dir" && -z "${RECALL_KEYCHAIN_SERVICE:-}" ]]; then
        echo "    Keeping the Keychain keys: RECALL_DATA_DIR is set, and the keys"
        echo "    also unlock ~/Recall. Set RECALL_KEYCHAIN_SERVICE to delete them."
    else
        for account in database-key media-key google-refresh-token; do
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
