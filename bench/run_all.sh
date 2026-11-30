#!/usr/bin/env bash
set -euo pipefail

bench_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$bench_dir"

smoke_flag=""
if [[ "${1:-}" == "--smoke" ]]; then
  smoke_flag="--smoke"
elif [[ $# -gt 0 ]]; then
  echo "unknown option: $1 (try --smoke)" >&2
  exit 2
fi

uv sync --all-groups --quiet

echo "==== power source and background apps"
mkdir -p results
uv run python conditions.py --out results/conditions.json

echo "==== data"
uv run python prepare_data.py

asr_status=0
diarization_status=0

echo "==== speech to text"
./run_asr.sh $smoke_flag || asr_status=$?

echo "==== diarization"
./run_diarization.sh $smoke_flag || diarization_status=$?

echo "==== results"
uv run python write_results.py > /dev/null
echo "wrote $bench_dir/results/RESULTS.md"

if [[ $asr_status -ne 0 || $diarization_status -ne 0 ]]; then
  echo "!! run_asr.sh exited $asr_status, run_diarization.sh exited $diarization_status" >&2
  exit 1
fi
