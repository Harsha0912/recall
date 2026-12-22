set -u
verb=$1
p=/private/tmp/recallnight
log=$p/night.log
summary() {
  echo "NOW $(date '+%m-%d %H:%M:%S')"
  grep -E '^(HEAD|MACOS|SEED|BUILD|NIGHT DONE)' "$log" 2>/dev/null
  echo "RUNS $(grep -c '^RUN ' "$log" 2>/dev/null) PASSED $(grep -c '^RUN .* EXIT 0' "$log" 2>/dev/null) FAILED $(grep '^RUN ' "$log" 2>/dev/null | grep -vc 'EXIT 0')"
  awk '/^NIGHT TOGETHER/{gsub(/[(),:]/," ");for(i=1;i<NF;i++)t[$i]+=$(i+1)} /^NIGHT LONG/{s+=$4;w+=$6;q+=$8;m=$0} /^NIGHT SOURCES/{c+=$8;f+=$12} /^NIGHT SERVER/{r+=$8;b+=$10} /^NIGHT APPS/{a+=$4;x+=$6;o=$0} END{print "TOTAL recorders lives " t["lives"]+0 " windows " t["windows"]+0 " busy " t["busy"]+0 " failed starts " t["failures"]+0 " problems " t["problems"]+0; print "TOTAL long sessions " s+0 " windows " w+0 " problems " q+0 " last: " m; print "TOTAL sources checks " c+0 " failed starts " f+0; print "TOTAL server rounds " r+0 " breaks " b+0; print "TOTAL AI apps answers " a+0 " wrong " x+0 " last: " o}' "$log" 2>/dev/null
  echo "FAILURES (first 40)"
  grep -E '^RUN .* EXIT [^0]|^error:|^FATAL' "$log" 2>/dev/null | cut -c1-420 | awk '!s[$0]++' | head -40
}
case "$verb" in
start)
  [ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 19; }
  mode=$2 seed=$3 hours=$4 here=$(cd "$(dirname "$0")/.." && pwd)
  [ -e "$p" ] && { echo ALREADY_STARTED; exit 0; }
  mkdir -p "$p"; cp "$0" "$p/night.sh"
  run="/bin/bash $p/night.sh loop $mode $seed $hours '$here'"
  if command -v tmux >/dev/null; then tmux new-session -d -s recallnight "$run" && echo "STARTED tmux"; else /usr/bin/screen -dmS recallnight /bin/bash -c "$run" && echo "STARTED screen"; fi
  sleep 20; cat "$log";;
wait)
  for i in $(seq 1 40); do grep -q '^NIGHT DONE' "$log" 2>/dev/null && break; sleep 30; done
  summary;;
loop)
  mode=$2 seed=$3 hours=$4 here=$5
  exec >>"$log" 2>&1
  end=$(($(date +%s) + hours * 3600))
  git clone -q "$here" "$p/src" && cd "$p/src" || { echo "FATAL clone"; exit 1; }
  git checkout -q --detach "$(git -C "$here" rev-parse HEAD)"
  echo "HEAD $(git rev-parse HEAD)"; echo "MACOS $(sw_vers -productVersion)"; echo "SEED $seed MODE $mode HOURS $hours"
  o="--disable-keychain --cache-path $p/cache"
  /usr/bin/caffeinate -i swift build $o --build-tests > "$p/build.log" 2>&1; code=$?
  echo "BUILD EXIT $code"
  [ $code -eq 0 ] || { grep -E 'error:' "$p/build.log" | cut -c1-400 | head -20; echo "NIGHT DONE build failed"; exit 1; }
  i=0
  while [ "$(date +%s)" -lt "$end" ]; do
    case "$mode" in
      recorders) names='realRecordersKeep';;
      session) names='oneLongSession';;
      timings) if [ $((i % 2)) -eq 0 ]; then names='sourcesRecordExactly'; else names='statusMatchesThePort'; fi;;
      apps) names='d_manyClients';;
      all) set -- realRecordersKeep oneLongSession sourcesRecordExactly statusMatchesThePort d_manyClients; shift $((i % 5)); names=$1;;
    esac
    mine=$((seed + i * 100000)); mkdir -p "$p/tmp$i"; began=$(date +%s)
    TMPDIR="$p/tmp$i/" RECALL_STRESS_SEED=$mine RECALL_STRESS_SECONDS=300 /usr/bin/caffeinate -i swift test $o --skip-build --no-parallel --filter "$names" > "$p/run$i.log" 2>&1 &
    child=$!; ( sleep 1500; kill -9 $child 2>/dev/null ) & guard=$!
    wait $child; code=$?; kill $guard 2>/dev/null
    grep -E '^NIGHT |^error:|Fatal|unexpected signal|✘' "$p/run$i.log" | sed 's/^✘/error: ✘/' | cut -c1-500 | head -60
    grep -Eq '^NIGHT (TOGETHER|LONG|SOURCES|SERVER|APPS)' "$p/run$i.log" || code=99
    echo "RUN $i $names seed $mine SECONDS $(($(date +%s) - began)) EXIT $code"
    if [ $code -eq 0 ]; then rm -f "$p/run$i.log"; else tail -5 "$p/run$i.log" | cut -c1-300 | sed 's/^/tail: /'; fi
    rm -rf "$p/tmp$i"; i=$((i + 1))
  done
  echo "NIGHT DONE";;
esac
