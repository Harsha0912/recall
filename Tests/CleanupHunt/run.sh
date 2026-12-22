#!/bin/bash
p=/private/tmp/recallclean; b="$1"; job="$2"
d="$p/recall-hunt-data-clean"; mkdir -p "$d"
go() { /usr/bin/perl -e 'alarm shift; exec @ARGV' 12000 "$b" "$@" 2>&1 | cut -c1-900 >> "$p/night.log"; echo "-- $1 exit ${PIPESTATUS[0]}" >> "$p/night.log"; }
echo "== $(date +%H:%M) $job" >> "$p/night.log"
case "$job" in
  big*) go series "$d" 1700 5;;
  small) go series "$d" 200 5; go series "$d" 800 5;;
  kills) go audits "$d" "$p/audit.dylib" 200; go kills "$d" "$p/audit.dylib" 100;;
  full) go full "$d" 100;;
  low) go low "$d" 1700;;
esac
rm -rf "$d"
touch "$p/done"
