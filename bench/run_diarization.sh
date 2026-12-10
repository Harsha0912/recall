#!/usr/bin/env bash
# Run the speaker diarization benchmark and write results/diarization.json
# and results/diarization.md.
#
# Usage:
#   ./run_diarization.sh                  every diarizer on the 10 minute clip
#   ./run_diarization.sh --smoke          every diarizer on the 60 second clip,
#                                         written to results/smoke/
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
#
# sherpa-onnx's clustering threshold of 1.0 comes from tune_sherpa.py, which
# picked it on a different AMI meeting (ES2002a), never on the scored clip.
# The "oracle" row is told the real number of speakers. Recall will never
# know that, so that row only shows how good the clustering could get.
# Diarization runs on AMI only. The LibriSpeech clip has one person reading
# at a time with pauses we added, so there is no "who spoke when" to get wrong.
DIARIZERS=(
  "sherpa-onnx-wespeaker|sherpa_onnx.sh|threshold=1.0|CPU (ONNX Runtime)"
  "sherpa-onnx-wespeaker-oracle|sherpa_onnx.sh|speakers=4|CPU (ONNX Runtime)"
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
  results_dir="$bench_dir/results/smoke"
else
  clip="ami_10min"
  results_dir="$bench_dir/results"
fi
clips_dir="$bench_dir/.cache/clips"
engines_dir="$results_dir/diarization"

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

echo "== recording power source and background apps"
uv run python conditions.py --out "$engines_dir/conditions.json"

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

  # Three timed runs, then three on the 60 second clip in the full run. See
  # run_asr.sh for why.
  failed="no"
  for run in 1 2 3; do
    echo "== $id: timed run $run of 3 on $clip"
    if ! uv run python measure.py --out "$out/timing-$run.json" -- \
        "diarizers/$runner" "$setting" "$clips_dir/$clip.wav" "$out/hypothesis-$run.rttm"; then
      echo "!! $id failed during timed run $run" >&2
      failed="yes"
      break
    fi
  done
  if [[ "$failed" == "yes" ]]; then
    continue
  fi

  if [[ "$mode" == "full" ]]; then
    for run in 1 2 3; do
      echo "== $id: short run $run of 3 on ami_60s, for the load-free estimate"
      uv run python measure.py --out "$out/short-timing-$run.json" -- \
        "diarizers/$runner" "$setting" "$clips_dir/ami_60s.wav" "$out/short-$run.rttm" > /dev/null \
        || echo "!! $id failed on the short clip, RTF without load stays empty" >&2
    done
  fi

  cp "$out/hypothesis-1.rttm" "$out/hypothesis.rttm"
  uv run python score_der.py "$clips_dir/$clip.rttm" "$out/hypothesis.rttm" --json "$out/der.json"
done

echo "== summary"
uv run python summarize_diarization.py "$engines_dir" "$clips_dir/$clip.wav" --mode "$mode"
