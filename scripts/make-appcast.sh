#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPOSITORY="Harsha0912/recall"
SPARKLE_ACCOUNT="io.github.harsha0912.recall.updates"

usage() {
    echo "usage: scripts/make-appcast.sh --release <folder> --tag <tag> --public-key <base64>" >&2
    echo "                               --sparkle-bin <folder> --out <new folder>" >&2
    echo "                               (--previous <last release>/release.json | --first-release)" >&2
    exit 2
}

fail() {
    echo "error: $*" >&2
    exit 1
}

release="" tag="" public_key="" sparkle_bin="" out="" previous="" first_release=0
while (($# > 0)); do
    if [[ "$1" == --first-release ]]; then
        first_release=1
        shift
        continue
    fi
    (($# >= 2)) || usage
    case "$1" in
        --release) release="$2" ;;
        --tag) tag="$2" ;;
        --public-key) public_key="$2" ;;
        --sparkle-bin) sparkle_bin="$2" ;;
        --out) out="$2" ;;
        --previous) previous="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[[ -n "$release" && -n "$tag" && -n "$public_key" && -n "$sparkle_bin" && -n "$out" ]] || usage
if [[ -n "$previous" ]]; then
    ((first_release == 0)) || usage
    sequence=(--previous "$previous")
else
    ((first_release == 1)) || fail "pass --previous <last release>/release.json, or --first-release only for the very first signed release"
    sequence=(--first-release)
fi

export LC_ALL=C
[[ "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ && "$tag" != latest ]] || fail "invalid release tag"
[[ ! -e "$out" && ! -L "$out" ]] || fail "the output folder already exists"
for tool in generate_appcast sign_update; do
    [[ -f "$sparkle_bin/$tool" && -x "$sparkle_bin/$tool" ]] || fail "Sparkle's $tool is not in the given folder"
done
sparkle_version="$(node -e '
const pins = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).pins ?? [];
const sparkle = pins.filter((pin) => pin.identity === "sparkle");
if (sparkle.length === 1) process.stdout.write(String(sparkle[0].state?.version ?? ""));
' "$ROOT/Package.resolved" 2>/dev/null)" || sparkle_version=""
[[ "$sparkle_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Package.resolved pins no single Sparkle version"
tools_version="$(sed -n '/^# [0-9][0-9.]*[[:space:]]*$/{s/^# //;s/[[:space:]]*$//;p;q;}' "$sparkle_bin/../CHANGELOG" 2>/dev/null)" ||
    tools_version=""
[[ "$tools_version" == "$sparkle_version" ]] ||
    fail "the Sparkle tools are not from the Sparkle $sparkle_version distribution the app links"
offers_options() {
    local tool="$1" help option
    shift
    help="$("$sparkle_bin/$tool" --help 2>&1)" || fail "Sparkle's $tool --help failed"
    for option in "$@"; do
        grep -Eq -- "^ +(-[A-Za-z], )?$option( |\$)" <<<"$help" || fail "Sparkle's $tool does not offer $option"
    done
}
offers_options generate_appcast --account --download-url-prefix --maximum-deltas --maximum-versions -o
offers_options sign_update --account

shopt -s nullglob
archives=("$release"/updates/Recall-*.zip)
shopt -u nullglob
((${#archives[@]} == 1)) || fail "the release needs exactly one updates/Recall-*.zip"
archive="${archives[0]}"
name="$(basename "$archive")"
[[ "$name" =~ ^Recall-[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.zip$ && -f "$archive" && ! -L "$archive" ]] ||
    fail "the update archive name or type is invalid"
[[ -f "$release/SHA256SUMS" ]] || fail "the release has no SHA256SUMS"
/usr/bin/python3 -IB "$ROOT/scripts/distribute.py" sequence "$release" "${sequence[@]}" >/dev/null || exit 1
read -r build short_version < <(node -e '
const manifest = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
process.stdout.write(`${manifest.build} ${manifest.version}\n`);
' "$release/release.json") && [[ -n "$build" && -n "$short_version" ]] || fail "release.json cannot be read"
sha256="$(awk -v entry="updates/$name" '$2 == entry { print $1 }' "$release/SHA256SUMS")"
[[ "$sha256" =~ ^[0-9a-f]{64}$ ]] || fail "SHA256SUMS has no single checksum for updates/$name"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/updates" "$work/app"
cp -p "$archive" "$work/updates/$name"
ditto -x -k "$work/updates/$name" "$work/app" || fail "the update archive cannot be unpacked"
[[ -d "$work/app/Recall.app" && ! -L "$work/app/Recall.app" ]] || fail "the update archive does not hold Recall.app"
[[ "$(find "$work/app" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" == 1 ]] ||
    fail "the update archive holds more than Recall.app"

echo "==> Generating the appcast for $name"
"$sparkle_bin/generate_appcast" \
    --account "$SPARKLE_ACCOUNT" \
    --download-url-prefix "https://github.com/$REPOSITORY/releases/download/$tag/" \
    --maximum-deltas 0 \
    --maximum-versions 1 \
    -o "$work/appcast.xml" \
    "$work/updates"
[[ -f "$work/appcast.xml" ]] || fail "generate_appcast wrote no appcast"
if ! tail -c 512 "$work/appcast.xml" | grep -Fq '<!-- sparkle-signatures:'; then
    echo "==> Signing the appcast"
    "$sparkle_bin/sign_update" --account "$SPARKLE_ACCOUNT" "$work/appcast.xml"
fi

echo "==> Checking the appcast offline"
node "$ROOT/scripts/appcast.mjs" check "$work/appcast.xml" \
    --public-key "$public_key" \
    --repository "$REPOSITORY" \
    --archive "$work/updates/$name" \
    --tag "$tag" \
    --sha256 "$sha256" \
    --version "$build" \
    --short-version "$short_version" \
    --app-plist "$work/app/Recall.app/Contents/Info.plist" >"$work/check.json"

mkdir "$out"
cp "$work/appcast.xml" "$out/appcast.xml"
echo ""
echo "Wrote $out/appcast.xml"
echo "Attach updates/$name and appcast.xml to the $tag release, then mark $tag as the latest release."
echo "Never edit appcast.xml by hand: any change breaks its signature."
