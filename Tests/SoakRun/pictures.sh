#!/bin/bash
set -u
reads=$1 work=$2
echo "PICTURES START $(date +%s) HEAD $(git rev-parse HEAD) $(sw_vers -productVersion) cpus $(sysctl -n hw.ncpu)"
flags="--disable-keychain -c release -Xswiftc -enable-testing"
swift build $flags --product SoakRun > "$work/build.log" 2>&1 || { grep -E 'error:' "$work/build.log" | cut -c1-300 | head -20; echo "BUILD FAILED"; exit 1; }
bin=$(swift build $flags --show-bin-path)
echo "BUILT"
for pair in "asis pool" "cpu reuse" "same paced" "none"; do
  for v in $pair; do "$bin/SoakRun" pictures $v $reads >> "$work/run.log" 2>&1 & done
  wait
done
sleep 7
echo "SOAK FINISHED $(date +%s)"
