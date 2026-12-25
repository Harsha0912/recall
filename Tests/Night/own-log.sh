#!/bin/bash
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for cloud Macs"; exit 3; }
to=$1
sudo -n perl -e 'alarm shift; exec @ARGV' 240 /usr/bin/log show --info --style compact --last 3h \
    --predicate 'subsystem == "io.github.harsha0912.recall"' > "$to" 2>&1
code=$?
echo "Recall's own log: $(wc -l < "$to") lines, code $code" | tee -a "$to"
