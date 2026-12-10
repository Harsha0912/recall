#!/usr/bin/env bash
# Run the whole benchmark: data prep, speech to text, diarization, then
# write results/RESULTS.md with both tables.
#
# Usage:
#   ./run_all.sh            the full benchmark on the 10 minute clip
#   ./run_all.sh --smoke    the quick version on the 60 second clip, written
#                           to results/smoke/ so the committed results stay
#
# Plug the laptop in for the full run. It downloads about 7 GB the first
# time and keeps the CPU and GPU busy for several minutes.
set -euo pipefail

bench_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$bench_dir"

# Left unquoted below on purpose, so an empty value passes no argument at all.
smoke_flag=""
results_dir="results"
if [[ "${1:-}" == "--smoke" ]]; then
  smoke_flag="--smoke"
  results_dir="results/smoke"
elif [[ $# -gt 0 ]]; then
  echo "unknown option: $1 (try --smoke)" >&2
  exit 2
fi

uv sync --all-groups --quiet

echo "==== power source and background apps"
mkdir -p "$results_dir"
uv run python conditions.py --out "$results_dir/conditions.json"

echo "==== data"
uv run python prepare_data.py

# Keep going if one half fails, so the other half's table still gets written.
asr_status=0
diarization_status=0

echo "==== speech to text"
./run_asr.sh $smoke_flag || asr_status=$?

echo "==== diarization"
./run_diarization.sh $smoke_flag || diarization_status=$?

echo "==== results"
uv run python write_results.py "$results_dir" > /dev/null
echo "wrote $bench_dir/$results_dir/RESULTS.md"

if [[ $asr_status -ne 0 || $diarization_status -ne 0 ]]; then
  echo "!! run_asr.sh exited $asr_status, run_diarization.sh exited $diarization_status" >&2
  exit 1
fi
