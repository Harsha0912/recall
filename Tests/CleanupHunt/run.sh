#!/bin/bash
p=/private/tmp/recallclean; b="$1"; job="$2"; d="$p/quiet"; mkdir -p "$d"
echo "== $(date +%H:%M) $job" >> "$p/night.log"
case "$job" in
  stalls) set -- "locked 180" "threads 330" "cost 300" "costoff 300";;
  calm) set -- "changing 1200" "still 1200" "excluded 1200" "paused 1200" "untrusted 1200";;
  busy) set -- "busy 600";;
esac
for x in "$@"; do ( set -- $x; "$b" "$1" "$d" "$2" > "$d/$1.log" 2>&1; echo "exit $?" >> "$d/$1.log" ) & done
wait
cat "$d"/*.log | cut -c1-300 >> "$p/night.log"
rm -rf "$d"; touch "$p/done"
