#!/bin/bash
plans=(pace use two load pace use chrome titles)
plan=${plans[$(( (RUN - 1) % ${#plans[@]} ))]}
export GAP_END=$(($(date +%s) + 2280))
RECALL_CLOUD_JOB=1 caffeinate -di "$TOOLS/start.sh" "$(git rev-parse HEAD)" "$OUT/work" "$plan"
