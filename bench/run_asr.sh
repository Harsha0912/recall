#!/usr/bin/env bash
# Run the speech-to-text benchmark and write results/asr.json and results/asr.md.
#
# Usage:
#   ./run_asr.sh                    every engine on both 10 minute clips, then
#                                   the chunked (live-like) test
#   ./run_asr.sh --smoke            the four "in smoke run" engines on the 60
#                                   second clip, written to results/smoke/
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

# The full run scores every engine on two clips: the four-person AMI meeting
# (people talk over each other) and the LibriSpeech clip (one person reads
# clearly). The smoke run uses the 60 second AMI clip only.
if [[ "$mode" == "smoke" ]]; then
  clips=(ami_60s)
  results_dir="$bench_dir/results/smoke"
else
  clips=(ami_10min librispeech_10min)
  results_dir="$bench_dir/results"
fi
clips_dir="$bench_dir/.cache/clips"
asr_dir="$results_dir/asr"

# The chunked (live-like) test, full run only. One line per engine:
# engine id | chunkings to run. "builtin" is FluidAudio's own streaming mode.
# See chunked.py.
CHUNKED=(
  "fluidaudio-parakeet-v2|fixed15 fixed30 vad builtin"
  "fluidaudio-parakeet-v3|fixed15 fixed30 vad builtin"
  "whisperkit-large-v3-turbo|fixed15 fixed30 vad"
  "whispercpp-large-v3-turbo|fixed15 fixed30 vad"
)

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
for tool in uv ffmpeg whisper-cli whisper-server whisperkit-cli swift curl; do
  command -v "$tool" > /dev/null || { echo "missing $tool, see README.md" >&2; exit 1; }
done
uv sync --all-groups --quiet

echo "== preparing data"
uv run python prepare_data.py

# Start from an empty results folder so old engines never mix into this table.
rm -rf "$asr_dir"
mkdir -p "$asr_dir"

echo "== recording power source and background apps"
uv run python conditions.py --out "$asr_dir/conditions.json"

for line in "${ENGINES[@]}"; do
  IFS="|" read -r id runner model tier runs_on in_smoke <<< "$line"
  should_run "$id" "$in_smoke" || continue

  echo "== $id: warm-up (downloads and compiles the model, not timed)"
  if ! "engines/$runner" "$model" "$clips_dir/ami_10s_warmup.wav" "$asr_dir/warmup-$id.txt"; then
    echo "!! $id failed during warm-up, skipping" >&2
    continue
  fi

  for clip in "${clips[@]}"; do
    out="$asr_dir/whole/$clip/$id"
    mkdir -p "$out"
    printf '{"id": "%s", "runner": "%s", "model": "%s", "tier": "%s", "runs_on": "%s"}\n' \
      "$id" "$runner" "$model" "$tier" "$runs_on" > "$out/meta.json"

    # Three timed runs. summarize.py reports the median of each number, so one
    # run slowed down by something else on the Mac does not decide the result.
    failed="no"
    for run in 1 2 3; do
      echo "== $id: timed run $run of 3 on $clip"
      if ! uv run python measure.py --out "$out/timing-$run.json" -- \
          "engines/$runner" "$model" "$clips_dir/$clip.wav" "$out/hypothesis-$run.txt"; then
        echo "!! $id failed during timed run $run on $clip" >&2
        failed="yes"
        break
      fi
    done
    if [[ "$failed" == "yes" ]]; then
      continue
    fi

    # In the full run, also time the 60 second clip three times. The model
    # takes about as long to load for any clip, so summarize.py can use the
    # gap between the two times to estimate the speed without loading.
    if [[ "$mode" == "full" ]]; then
      for run in 1 2 3; do
        echo "== $id: short run $run of 3 on ami_60s, for the load-free estimate"
        uv run python measure.py --out "$out/short-timing-$run.json" -- \
          "engines/$runner" "$model" "$clips_dir/ami_60s.wav" "$out/short-$run.txt" > /dev/null \
          || echo "!! $id failed on the short clip, RTF without load stays empty" >&2
      done
    fi

    # WER comes from the first run. summarize.py checks whether runs 2 and 3
    # wrote the same text and says so in the table if not. Only AMI clips have
    # the word timings needed to split WER by overlap.
    cp "$out/hypothesis-1.txt" "$out/hypothesis.txt"
    if [[ -f "$clips_dir/$clip.words.tsv" ]]; then
      uv run python score_wer.py "$clips_dir/$clip.txt" "$out/hypothesis.txt" \
        --words "$clips_dir/$clip.words.tsv" --json "$out/wer.json"
    else
      uv run python score_wer.py "$clips_dir/$clip.txt" "$out/hypothesis.txt" --json "$out/wer.json"
    fi
  done
done

if [[ "$mode" == "full" ]]; then
  for line in "${CHUNKED[@]}"; do
    IFS="|" read -r id chunkings <<< "$line"
    should_run "$id" "yes" || continue
    for clip in "${clips[@]}"; do
      for chunking in $chunkings; do
        echo "== $id: chunked run ($chunking) on $clip"
        uv run python chunked.py "$id" "$clip" "$chunking" "$asr_dir/chunked/$clip/$id-$chunking" \
          || echo "!! $id failed the $chunking chunked run on $clip" >&2
      done
    done
  done
fi

echo "== summary"
uv run python summarize.py "$asr_dir" --mode "$mode"
