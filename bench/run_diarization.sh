#!/usr/bin/env bash
# Run the speaker diarization benchmark and write results/diarization.json
# and results/diarization.md.
#
# Usage:
#   ./run_diarization.sh                  every diarizer on the 10 minute clip
#   ./run_diarization.sh --smoke          every diarizer on the 60 second clip
#   ./run_diarization.sh --engines a,b    only the diarizers with these ids
#   ./run_diarization.sh --list           print the diarizer ids and stop
#
# See README.md for what each step does and how to read the numbers.
set -euo pipefail

bench_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$bench_dir"

# One line per diarizer: id | runner script | setting | runs on
# Every diarizer is small and fast, so smoke mode runs all of them on the
# short clip instead of picking a subset.
DIARIZERS=(
  "sherpa-onnx-wespeaker|sherpa_onnx.sh|wespeaker_en_voxceleb_resnet34_LM.onnx|CPU (ONNX Runtime)"
  "fluidaudio-offline|fluidaudio.sh|offline|Neural Engine (CoreML)"
  "fluidaudio-streaming|fluidaudio.sh|streaming|Neural Engine (CoreML)"
)

mode="full"
only_engines=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --smoke) mode="smoke" ;;
    --engines) only_engines="$2"; shift ;;
    --list)
      for line in "${DIARIZERS[@]}"; do echo "${line%%|*}"; done
      exit 0
      ;;
    *) echo "unknown option: $1 (try --smoke, --engines or --list)" >&2; exit 2 ;;
  esac
  shift
done

if [[ "$mode" == "smoke" ]]; then
  clip="ami_60s"
else
  clip="ami_10min"
fi
clips_dir="$bench_dir/.cache/clips"
engines_dir="$bench_dir/results/diarization"

echo "== checking tools"
for tool in uv ffmpeg swift curl; do
  command -v "$tool" > /dev/null || { echo "missing $tool, see README.md" >&2; exit 1; }
done
uv sync --all-groups --quiet

echo "== preparing data"
uv run python prepare_data.py

# Start from an empty results folder so old diarizers never mix into this table.
rm -rf "$engines_dir"
mkdir -p "$engines_dir"

for line in "${DIARIZERS[@]}"; do
  IFS="|" read -r id runner setting runs_on <<< "$line"
  if [[ -n "$only_engines" && ",$only_engines," != *",$id,"* ]]; then
    continue
  fi
  out="$engines_dir/$id"
  mkdir -p "$out"
  printf '{"id": "%s", "runner": "%s", "setting": "%s", "runs_on": "%s"}\n' \
    "$id" "$runner" "$setting" "$runs_on" > "$out/meta.json"

  echo "== $id: warm-up (downloads and compiles the models, not timed)"
  if ! "diarizers/$runner" "$setting" "$clips_dir/ami_10s_warmup.wav" "$out/warmup.rttm"; then
    echo "!! $id failed during warm-up, skipping" >&2
    continue
  fi

  echo "== $id: timed run on $clip"
  if ! uv run python measure.py --out "$out/timing.json" -- \
      "diarizers/$runner" "$setting" "$clips_dir/$clip.wav" "$out/hypothesis.rttm"; then
    echo "!! $id failed during the timed run" >&2
    continue
  fi
  uv run python score_der.py "$clips_dir/$clip.rttm" "$out/hypothesis.rttm" --json "$out/der.json"
done

echo "== summary"
uv run python summarize_diarization.py "$engines_dir" "$clips_dir/$clip.wav" --mode "$mode"
