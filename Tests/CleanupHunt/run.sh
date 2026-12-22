#!/bin/bash
p=/private/tmp/recallclean; b="$1"; job="$2"
d="$p/recall-hunt-data-clean"; mkdir -p "$d"
go() { /usr/bin/perl -e 'alarm shift; exec @ARGV' 12000 "$b" "$@" 2>&1 | cut -c1-900 >> "$p/night.log"; echo "-- $1 exit ${PIPESTATUS[0]}" >> "$p/night.log"; }
echo "== $(date +%H:%M) $job" >> "$p/night.log"
case "$job" in
  big*) go series "$d" 250 5 3400;;
  s200) go series "$d" 200 5;;
  s800) go series "$d" 800 5;;
  audits) go audits "$d" "$p/audit.dylib" 200;;
  kills-*) IFS=- read -r _ variant part <<< "$job"; go kills "$d" "$p/audit.dylib" 100 "$variant" "$part";;
  full-*) go full "$d" 100 "${job#full-}";;
  low*) go low "$d" 250 "${job#low}";;
esac
rm -rf "$d"
touch "$p/done"
