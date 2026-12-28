#!/bin/bash
RECALL_CLOUD_JOB=1 caffeinate -di "$TOOLS/start.sh" "$(git rev-parse HEAD)" "$OUT/work" chrome
