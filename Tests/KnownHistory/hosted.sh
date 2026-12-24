#!/bin/bash
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || { echo "Only for GitHub's own Macs"; exit 2; }
p=/private/tmp/recallclean
[ ! -e "$p" ] || exit 18
repo=$(git rev-parse --show-toplevel); mkdir -p "$p" "$RUNNER_TEMP/sealed"
git clone -q "$repo" "$p/src" && cd "$p/src" || exit 20
[ "$(git rev-parse HEAD)" = "$GITHUB_SHA" ] || { echo "FAIL commit"; exit 21; }
seal() {
  /usr/bin/openssl rand -hex 32 > "$p/pass"
  tar -czf - -C "$p" night.log run.out | /usr/bin/openssl enc -aes-256-cbc -salt -pbkdf2 -pass "file:$p/pass" -out "$RUNNER_TEMP/sealed/log.enc"
  /usr/bin/openssl rsautl -encrypt -pubin -inkey "$p/kept/log.pem" -in "$p/pass" -out "$RUNNER_TEMP/sealed/pass.enc"
  rm -f "$p/pass"
}
: > "$p/night.log"; : > "$p/run.out"
{ echo "HEAD $(git rev-parse HEAD)"; sw_vers; sysctl -n hw.ncpu hw.memsize; df -g /private/tmp | tail -1; } | tee -a "$p/night.log"
mkdir -p "$p/kept"; cp Tests/KnownHistory/run.sh Tests/KnownHistory/log.pem "$p/kept/"
if [ -n "${KNOWN_PIN:-}" ]; then
  git fetch -q --depth 1 https://github.com/Harsha0912/recall.git "$KNOWN_PIN" && git checkout -q --detach "$KNOWN_PIN" && [ "$(git rev-parse HEAD)" = "$KNOWN_PIN" ] || { echo "FAIL pin"; exit 21; }
fi
echo "APP $(git rev-parse HEAD)" | tee -a "$p/night.log"
s=$(date +%s)
swift build -c release -Xswiftc -enable-testing --disable-keychain --product RecallApp > "$p/build.log" 2>&1; code=$?
echo "BUILD EXIT $code SECONDS $(($(date +%s) - s))" | tee -a "$p/night.log"
[ "$code" = 0 ] || { grep -E 'error:|fatal' "$p/build.log" | cut -c1-300 | sort -u | head -20; exit 23; }
cp "$p/kept/run.sh" "$p/night.sh"
( for i in 1 2 3; do echo "ROUND $i" >> "$p/night.log"; /bin/bash "$p/night.sh" today; done ) > "$p/run.out" 2>&1 & job=$!
while kill -0 "$job" 2>/dev/null; do
  sleep 60; seal
  echo "$(date +%H:%M) turns started $(grep -c '^TURN' "$p/night.log"), parts over $(grep -c '^PART' "$p/night.log")"
done
seal
echo "SCRIPT OVER"
