#!/bin/bash
set -u
if [ "${GITHUB_ACTIONS:-}" != true ]; then
  echo "Only on a GitHub Mac."
  echo "CHECKS: 0 ran, 1 failed"
  exit 1
fi

ran=0
failed=0
finish() {
  code=$?
  trap - EXIT
  if [ "$code" -ne 0 ] && [ "$failed" -eq 0 ]; then failed=1; fi
  echo "CHECKS: $ran ran, $failed failed"
  [ "$failed" -eq 0 ] || exit 1
  exit 0
}
trap finish EXIT
trap 'exit 143' INT TERM HUP
stop() {
  echo "STOPPED: $1"
  exit 1
}

name=Tailscale-1.106.7-macos.pkg
app=/Applications/Tailscale.app
tool="$app/Contents/MacOS/Tailscale"
work=$(mktemp -d) || stop "no folder"

running() { pgrep -x Tailscale >/dev/null; }
everything() { pgrep -il tailscale || echo "nothing with that name runs"; }

show() {
  local bytes
  bytes=$(wc -c <"$2" | tr -d ' ')
  echo "$1, $bytes bytes:"
  sed -E 's#https://login\.tailscale\.com[^"[:space:]]*#<sign-in link>#g' "$2" | head -c 1500
  echo
}

ask() {
  local pid ended
  echo "-- $*"
  TAILSCALE_BE_CLI=1 "$tool" "$@" >"$work/out" 2>"$work/err" </dev/null &
  pid=$!
  ended=no
  for _ in $(seq 1 80); do
    if ! kill -0 "$pid" 2>/dev/null; then
      ended=yes
      break
    fi
    sleep 0.1
  done
  if [ "$ended" = no ]; then
    kill -9 "$pid" 2>/dev/null
    echo "no end after 8 seconds"
  fi
  wait "$pid" 2>/dev/null
  echo "exit $?"
  show "output" "$work/out"
  show "errors" "$work/err"
}

state() {
  local label=$1 wanted=$2 found
  echo
  echo "== $label"
  if running; then found=open; else found=closed; fi
  echo "app: $found, wanted: $wanted"
  everything
  ask serve status --json
  ask status --peers=false --json
  if running; then after=open; else after=closed; fi
  ran=$((ran + 1))
  if [ "$found" != "$wanted" ] || [ "$after" != "$wanted" ]; then
    failed=$((failed + 1))
    echo "NOT THE WANTED STATE: before $found, after $after"
  fi
}

[ ! -e "$app" ] || stop "the app is here already"
curl -fsSL --proto '=https' --max-time 180 -o "$work/$name" "https://pkgs.tailscale.com/stable/$name" ||
  stop "no download"
shasum -a 256 "$work/$name" | cut -d' ' -f1
pkgutil --check-signature "$work/$name" >"$work/signature" || stop "signature refused"
grep -q '(W5364U7YZB)' "$work/signature" || stop "another signer"
sudo -n installer -pkg "$work/$name" -target / >"$work/install" 2>&1 || stop "not installed"
codesign --verify --deep --strict "$app" || stop "app signature refused"
defaults read "$app/Contents/Info" CFBundleShortVersionString
sw_vers -productVersion

sleep 5
state "installed, not opened by this script" closed

open -g "$app" || stop "could not open the app"
for _ in $(seq 1 30); do
  if running; then break; fi
  sleep 0.5
done
sleep 10
state "open, probably not allowed by macOS yet, not signed in" open

killall Tailscale
for _ in $(seq 1 40); do
  if ! running; then break; fi
  sleep 0.5
done
sleep 3
state "after killall, which is not the same as choosing Quit" closed
