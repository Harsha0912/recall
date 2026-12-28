#!/bin/bash
plans=(titles use load two)
plan=${plans[$(( (RUN - 1) % ${#plans[@]} ))]}
RECALL_CLOUD_JOB=1 caffeinate -di "$TOOLS/start.sh" "$(git rev-parse HEAD)" "$OUT/work" "$plan"
