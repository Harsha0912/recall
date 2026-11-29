#!/usr/bin/env bash
# Run the speech-to-text benchmark and write results/asr.json and results/asr.md.
#
# Usage:
#   ./run_asr.sh                    every engine on the 10 minute clip
#   ./run_asr.sh --smoke            60 second clip, smallest model of each engine
#   ./run_asr.sh --engines a,b      only the engines with these ids
#   ./run_asr.sh --list             print the engine ids and stop
#
# See README.md for what each step does and how to read the numbers.
set -euo pipefail

bench_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$bench_dir"

# One line per engine: id | runner script | model | tier | runs on | in smoke run
# "tier" is the Recall transcription tier the option is a candidate for:
# heavy for Macs with plenty of memory, light for an 8 GB MacBook Air.
ENGINES=(
  "whispercpp-large-v3-turbo|whisper_cpp.sh|large-v3-turbo|heavy|GPU (Metal)|no"
  "whispercpp-small.en|whisper_cpp.sh|small.en|light|GPU (Metal)|no"
  "whispercpp-base.en|whisper_cpp.sh|base.en|light|GPU (Metal)|yes"
  "whisperkit-large-v3-turbo|whisperkit.sh|large-v3-v20240930_turbo|heavy|Neural Engine (CoreML)|no"
  "whisperkit-base.en|whisperkit.sh|base.en|light|Neural Engine (CoreML)|yes"
  "parakeet-mlx-tdt-0.6b-v2|parakeet_mlx.sh|mlx-community/parakeet-tdt-0.6b-v2|heavy|GPU (MLX)|yes"
  "fluidaudio-parakeet-v3|fluidaudio.sh|v3|light|Neural Engine (CoreML)|yes"
  "fluidaudio-parakeet-v2|fluidaudio.sh|v2|light|Neural Engine (CoreML)|no"
)

mode="full"
only_engines=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --smoke) mode="smoke" ;;
    --engines) only_engines="$2"; shift ;;
    --list)
      for line in "${ENGINES[@]}"; do echo "${line%%|*}"; done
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
engines_dir="$bench_dir/results/asr"

# Returns success if this engine should run, given --smoke and --engines.
should_run() {
  local id="$1" in_smoke="$2"
  if [[ -n "$only_engines" ]]; then
    [[ ",$only_engines," == *",$id,"* ]]
  elif [[ "$mode" == "smoke" ]]; then
    [[ "$in_smoke" == "yes" ]]
  else
    true
  fi
}

echo "== checking tools"
for tool in uv ffmpeg whisper-cli whisperkit-cli swift; do
  command -v "$tool" > /dev/null || { echo "missing $tool, see README.md" >&2; exit 1; }
done
uv sync --all-groups --quiet

echo "== preparing data"
uv run python prepare_data.py

# Start from an empty results folder so old engines never mix into this table.
rm -rf "$engines_dir"
mkdir -p "$engines_dir"

echo "== recording power source and background apps"
uv run python conditions.py --out "$engines_dir/conditions.json"

for line in "${ENGINES[@]}"; do
  IFS="|" read -r id runner model tier runs_on in_smoke <<< "$line"
  should_run "$id" "$in_smoke" || continue
  out="$engines_dir/$id"
  mkdir -p "$out"
  printf '{"id": "%s", "runner": "%s", "model": "%s", "tier": "%s", "runs_on": "%s"}\n' \
    "$id" "$runner" "$model" "$tier" "$runs_on" > "$out/meta.json"

  echo "== $id: warm-up (downloads and compiles the model, not timed)"
  if ! "engines/$runner" "$model" "$clips_dir/ami_10s_warmup.wav" "$out/warmup.txt"; then
    echo "!! $id failed during warm-up, skipping" >&2
    continue
  fi

  # Three timed runs. summarize.py reports the median of each number, so one
  # run slowed down by something else on the Mac does not decide the result.
  failed="no"
  for run in 1 2 3; do
    echo "== $id: timed run $run of 3 on $clip"
    if ! uv run python measure.py --out "$out/timing-$run.json" -- \
        "engines/$runner" "$model" "$clips_dir/$clip.wav" "$out/hypothesis-$run.txt"; then
      echo "!! $id failed during timed run $run" >&2
      failed="yes"
      break
    fi
  done
  if [[ "$failed" == "yes" ]]; then
    continue
  fi

  # In the full run, also time the 60 second clip three times. The model takes
  # about as long to load for both clips, so summarize.py can use the gap
  # between the two times to estimate the speed without loading.
  if [[ "$mode" == "full" ]]; then
    for run in 1 2 3; do
      echo "== $id: short run $run of 3 on ami_60s, for the load-free estimate"
      uv run python measure.py --out "$out/short-timing-$run.json" -- \
        "engines/$runner" "$model" "$clips_dir/ami_60s.wav" "$out/short-$run.txt" > /dev/null \
        || echo "!! $id failed on the short clip, RTF without load stays empty" >&2
    done
  fi

  # WER comes from the first run. summarize.py checks whether runs 2 and 3
  # wrote the same text and says so in the table if not.
  cp "$out/hypothesis-1.txt" "$out/hypothesis.txt"
  uv run python score_wer.py "$clips_dir/$clip.txt" "$out/hypothesis.txt" \
    --words "$clips_dir/$clip.words.tsv" --json "$out/wer.json"
done

echo "== summary"
uv run python summarize.py "$engines_dir" "$clips_dir/$clip.wav" --mode "$mode"
