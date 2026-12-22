#!/bin/bash
p=/private/tmp/recallclean; b="$1"; job="$2"
d="$p/recall-hunt-data-clean"; mkdir -p "$d"
go() { /usr/bin/perl -e 'alarm shift; exec @ARGV' 12000 "$b" "$@" 2>&1 | while IFS= read -r l; do echo "${l:0:900}" >> "$p/night.log"; echo "${l:0:900}" >> "$HOME/recallclean.log"; sync; done; echo "-- $1 exit ${PIPESTATUS[0]}" >> "$p/night.log"; }
echo "== $(date +%H:%M) $job" >> "$p/night.log"
case "$job" in
  big*) go series "$d" 250 5 3400;;
  s200) go series "$d" 200 5;;
  s800) go series "$d" 800 5;;
  audits) go audits "$d" "$p/audit.dylib" 200;;
  kills-*) IFS=- read -r _ variant part <<< "$job"; go kills "$d" "$p/audit.dylib" 100 "$variant" "$part";;
  full-*) go full "$d" 100 "${job#full-}";;
  one-*) IFS=- read -r _ held variant _ <<< "$job"; go low "$d" 250 "$held" "$variant";;
  low*) go low "$d" 250 "${job#low}";;
esac
rm -rf "$d"
touch "$p/done"
