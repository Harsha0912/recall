#!/usr/bin/env bash
# Installs Recall.app and puts the `recall` command on your PATH. No sudo.
#
# Usage: scripts/install.sh [--app PATH] [--prefix DIR] [--bin-dir DIR] [--force]
#
#   --app PATH     Install this Recall.app instead of building one.
#   --prefix DIR   Folder to copy Recall.app into. Default: ~/Applications.
#                  /Applications works too if you can write to it.
#   --bin-dir DIR  Folder for the `recall` link. Default: ~/.local/bin.
#   --force        If the installed copy is running, quit it, replace it and
#                  open it again. Also replaces a `recall` file that is not
#                  our link.
#
# Running it again is safe: it replaces the app and the link.
#
# Why upgrading keeps your permissions
# ------------------------------------
# macOS ties the Accessibility, Screen Recording and Microphone switches,
# and the Keychain's list of programs allowed to read Recall's keys, to the
# bundle ID (io.github.harsha0912.recall) and the signing certificate. It
# does not care about the file. So replacing Recall.app with a newer build
# signed by the same "Apple Development" certificate keeps every grant.
# An ad hoc build has no certificate, so every new build looks like a
# different app to macOS. This script warns loudly about that.

set -euo pipefail

BUNDLE_ID="io.github.harsha0912.recall"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

app=""
prefix="$HOME/Applications"
bin_dir="$HOME/.local/bin"
force=false

usage() {
    cat <<'USAGE'
Installs Recall.app and puts the `recall` command on your PATH. No sudo.

Usage: scripts/install.sh [--app PATH] [--prefix DIR] [--bin-dir DIR] [--force]

  --app PATH     Install this Recall.app instead of building one.
  --prefix DIR   Folder to copy Recall.app into. Default: ~/Applications.
                 /Applications works too if you can write to it.
  --bin-dir DIR  Folder for the `recall` link. Default: ~/.local/bin.
  --force        If the installed copy is running, quit it, replace it and
                 open it again. Also replaces a `recall` file that is not
                 our link.

USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) app="${2:?--app needs a path}"; shift 2 ;;
        --prefix) prefix="${2:?--prefix needs a folder}"; shift 2 ;;
        --bin-dir) bin_dir="${2:?--bin-dir needs a folder}"; shift 2 ;;
        --force) force=true; shift ;;
        -h | --help) usage; exit 0 ;;
        *) echo "error: unknown option $1" >&2; usage >&2; exit 2 ;;
    esac
done

# shellcheck source=scripts/lib/app-process.sh
source "$REPO/scripts/lib/app-process.sh"

if [[ -z "$app" ]]; then
    echo "==> Building Recall.app"
    "$REPO/scripts/build-app.sh"
    app="$REPO/build/Recall.app"
fi
app="${app%/}"
if [[ ! -x "$app/Contents/MacOS/RecallApp" || ! -x "$app/Contents/MacOS/recall" ]]; then
    echo "error: $app is not a Recall.app build (Contents/MacOS/RecallApp and recall are missing)" >&2
    exit 1
fi

dest="$prefix/Recall.app"
link="$bin_dir/recall"

mkdir -p "$prefix" "$bin_dir"
if [[ ! -w "$prefix" ]]; then
    echo "error: cannot write to $prefix. Pick another folder with --prefix." >&2
    exit 1
fi

if [[ -e "$link" && ! -L "$link" && "$force" != true ]]; then
    echo "error: $link exists and is not a link. Move it away or pass --force." >&2
    exit 1
fi

# Only the copy at $dest counts. Another Recall running from somewhere
# else, such as build/Recall.app, is left alone.
was_running=false
if [[ -n "$(app_pids "$dest")" ]]; then
    if [[ "$force" != true ]]; then
        echo "error: Recall is running from $dest. Quit it from its menu, or pass --force." >&2
        exit 1
    fi
    was_running=true
    quit_app "$dest"
fi

echo "==> Copying Recall.app to $dest"
# Copy next to the old app, then swap, so a failed copy never leaves a
# half-installed app behind.
rm -rf "$dest.new"
ditto "$app" "$dest.new"
rm -rf "$dest"
mv "$dest.new" "$dest"

echo "==> Linking $link"
ln -sfn "$dest/Contents/MacOS/recall" "$link"

signature="$(codesign -dv "$dest" 2>&1 || true)"
if grep -q "Signature=adhoc" <<<"$signature" || grep -q "not signed" <<<"$signature"; then
    cat <<'WARN'

!!! WARNING: this Recall.app has no Apple Development signature (ad hoc or
!!! unsigned). macOS treats every new build as a different app, so after
!!! each rebuild:
!!!   - the Keychain asks for your login password before Recall can open
!!!     its database, and
!!!   - the Accessibility, Screen Recording and Microphone switches stop
!!!     working until you turn them off and on again.
!!! Fix it once with a free certificate: Xcode > Settings > Accounts, sign
!!! in with your Apple ID, Manage Certificates, +, Apple Development. Then
!!! run this script again. README.md explains more.

WARN
fi

if [[ "$was_running" == true ]]; then
    echo "==> Opening Recall again"
    open_app "$dest"
fi

echo ""
echo "Installed $dest (bundle ID $BUNDLE_ID)."
case ":$PATH:" in
    *":$bin_dir:"*) echo "The recall command is ready: recall status" ;;
    *)
        echo "Add $bin_dir to your PATH to use the recall command:"
        echo "  echo 'export PATH=\"$bin_dir:\$PATH\"' >> ~/.zshrc   # then open a new terminal"
        ;;
esac
echo ""
echo "Start Recall:     open \"$dest\""
echo "Start at login:   the welcome window, or: recall login-item enable"
echo "Upgrade later:    run this script again. Your permissions stay."
echo ""
"$dest/Contents/MacOS/recall" permissions
