#!/usr/bin/env bash

set -euo pipefail

BUNDLE_ID="io.github.harsha0912.recall"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

app=""
prefix="$HOME/Applications"
bin_dir="$HOME/.local/bin"
force=false
allow_signature_downgrade=false

usage() {
    cat <<'USAGE'
Installs Recall.app and puts the `recall` command on your PATH. No sudo.

Usage: scripts/install.sh [--app PATH] [--prefix DIR] [--bin-dir DIR] [--force]
                          [--allow-signature-downgrade]

  --app PATH     Install this Recall.app instead of building one.
  --prefix DIR   Folder to copy Recall.app into. Default: ~/Applications.
                 /Applications works too if you can write to it.
  --bin-dir DIR  Folder for the `recall` link. Default: ~/.local/bin.
  --force        If the installed copy is running, quit it, replace it and
                 open it again. Also replaces a `recall` file that is not
                 our link.
  --allow-signature-downgrade
                 Replace a certificate-signed app with an ad hoc or unsigned
                 build. macOS may ask for permissions and Keychain access again.

USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) app="${2:?--app needs a path}"; shift 2 ;;
        --prefix) prefix="${2:?--prefix needs a folder}"; shift 2 ;;
        --bin-dir) bin_dir="${2:?--bin-dir needs a folder}"; shift 2 ;;
        --force) force=true; shift ;;
        --allow-signature-downgrade) allow_signature_downgrade=true; shift ;;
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

if [[ -d "$link" && ! -L "$link" ]]; then
    echo "error: $link is a directory. Pick another folder with --bin-dir." >&2
    exit 1
fi
if [[ -e "$link" && ! -L "$link" && "$force" != true ]]; then
    echo "error: $link exists and is not a link. Move it away or pass --force." >&2
    exit 1
fi

signature_kind() {
    local details
    if details="$(LC_ALL=C codesign -dvv "$1" 2>&1)"; then
        if grep -qx 'Signature=adhoc' <<<"$details"; then
            echo "ad hoc"
            return
        elif grep -q '^Authority=' <<<"$details"; then
            echo "certificate"
            return
        fi
    elif [[ "$details" == *": code object is not signed at all" ]]; then
        echo "unsigned"
        return
    fi
    echo "error: could not determine the code signature of $1. Check it with codesign -dvv before installing." >&2
    return 1
}

was_running=false
replaced=false
link_stage=""
remove_stage() {
    rm -rf "$1" || echo "warning: could not remove $1" >&2
}

rollback_install() {
    if [[ -n "$link_stage" ]]; then
        remove_stage "$link_stage"
    fi
    if [[ "$replaced" == true ]]; then
        mv "$dest" "$stage/Recall.app" || return 1
    fi
    if [[ -e "$stage/previous.app" || -L "$stage/previous.app" ]]; then
        mv "$stage/previous.app" "$dest" || return 1
    fi
    remove_stage "$stage"
    if [[ "$was_running" == true ]]; then
        open_app "$dest"
    fi
}

stage="$(mktemp -d "$prefix/.recall-install.XXXXXXXX")"
trap rollback_install EXIT
ditto "$app" "$stage/Recall.app"

plist="$stage/Recall.app/Contents/Info.plist"
if ! /usr/bin/plutil -lint "$plist" >/dev/null 2>&1; then
    echo "error: missing or invalid app Info.plist" >&2
    exit 1
fi
if /usr/bin/plutil -type RecallVerificationOnly "$plist" >/dev/null 2>&1; then
    echo "error: cannot install a verification-only build" >&2
    exit 1
fi

incoming="$(signature_kind "$stage/Recall.app")"
if [[ "$incoming" == certificate ]]; then
    if ! codesign --verify --deep --strict "$stage/Recall.app"; then
        echo "error: signature verification failed for the staged Recall.app. Rebuild it before installing." >&2
        exit 1
    fi
else
    cat >&2 <<WARN
WARNING: This Recall.app build is $incoming. After a rebuild, macOS may ask
for Keychain access again. You may need to grant Accessibility, Screen
Recording and Microphone permissions again.
To use a consistent signing identity, rebuild with an Apple Development
certificate. See "Why the signing step matters" in README.md.
WARN
    if [[ -e "$dest" ]]; then
        installed="$(signature_kind "$dest")"
        if [[ "$installed" == certificate && "$allow_signature_downgrade" != true ]]; then
            echo "error: keeping the certificate-signed app. To accept this risk, pass --allow-signature-downgrade. --force alone will not downgrade it." >&2
            exit 1
        fi
    fi
fi

link_stage="$(mktemp -d "$bin_dir/.recall-link.XXXXXXXX")"
if [[ -n "$(app_pids "$dest")" ]]; then
    if [[ "$force" != true ]]; then
        echo "error: Recall is running from $dest. Quit it from its menu, or pass --force." >&2
        exit 1
    fi
    was_running=true
    quit_app "$dest"
fi

echo "==> Installing Recall.app at $dest"
if [[ -e "$dest" || -L "$dest" ]]; then
    mv "$dest" "$stage/previous.app"
fi
mv "$stage/Recall.app" "$dest"
replaced=true

echo "==> Linking $link"
ln -s "$dest/Contents/MacOS/recall" "$link_stage/recall"
mv -fh "$link_stage/recall" "$link"
trap - EXIT
remove_stage "$stage"
remove_stage "$link_stage"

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
echo "Upgrade later:    use the same signing identity. macOS may ask for permissions again."
echo ""
"$dest/Contents/MacOS/recall" permissions
