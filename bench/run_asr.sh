#!/usr/bin/env bash
set -euo pipefail

bench_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$bench_dir"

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
  clips=(ami_60s)
  results_dir="$bench_dir/results/smoke"
else
  clips=(ami_10min librispeech_10min)
  results_dir="$bench_dir/results"
  if [[ -n "$only_engines" ]]; then
    mode="partial"
    results_dir="$bench_dir/results/partial"
  fi
fi
clips_dir="$bench_dir/.cache/clips"
asr_dir="$results_dir/asr"

CHUNKED=(
  "fluidaudio-parakeet-v2|fixed15 fixed30 vad builtin"
  "fluidaudio-parakeet-v3|fixed15 fixed30 vad builtin"
  "whisperkit-large-v3-turbo|fixed15 fixed30 vad"
  "whispercpp-large-v3-turbo|fixed15 fixed30 vad"
)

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

rm -rf "$asr_dir"
mkdir -p "$asr_dir"

echo "== recording power source and background apps"
uv run python conditions.py --out "$asr_dir/conditions.json"

for line in "${ENGINES[@]}"; do
  IFS="|" read -r id runner model tier runs_on in_smoke <<< "$line"
  should_run "$id" "$in_smoke" || continue

  for clip in "${clips[@]}"; do
    out="$asr_dir/whole/$clip/$id"
    mkdir -p "$out"
    printf '{"id": "%s", "runner": "%s", "model": "%s", "tier": "%s", "runs_on": "%s"}\n' \
      "$id" "$runner" "$model" "$tier" "$runs_on" > "$out/meta.json"
  done

  echo "== $id: warm-up (downloads and compiles the model, not timed)"
  if ! "engines/$runner" "$model" "$clips_dir/ami_10s_warmup.wav" "$asr_dir/warmup-$id.txt"; then
    echo "!! $id failed during warm-up, skipping" >&2
    continue
  fi

  for clip in "${clips[@]}"; do
    out="$asr_dir/whole/$clip/$id"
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

    if [[ "$mode" != "smoke" ]]; then
      for run in 1 2 3; do
        echo "== $id: short run $run of 3 on ami_60s, for the load-free estimate"
        uv run python measure.py --out "$out/short-timing-$run.json" -- \
          "engines/$runner" "$model" "$clips_dir/ami_60s.wav" "$out/short-$run.txt" > /dev/null \
          || echo "!! $id failed on the short clip, RTF without load stays empty" >&2
      done
    fi

    cp "$out/hypothesis-1.txt" "$out/hypothesis.txt"
    if [[ -f "$clips_dir/$clip.words.tsv" ]]; then
      uv run python score_wer.py "$clips_dir/$clip.txt" "$out/hypothesis.txt" \
        --words "$clips_dir/$clip.words.tsv" --json "$out/wer.json"
    else
      uv run python score_wer.py "$clips_dir/$clip.txt" "$out/hypothesis.txt" --json "$out/wer.json"
    fi
  done
done

if [[ "$mode" != "smoke" ]]; then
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
