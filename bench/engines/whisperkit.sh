#!/usr/bin/env bash
# Transcribe a WAV file with WhisperKit (Argmax, CoreML on the Neural Engine).
#
# Usage: engines/whisperkit.sh <model> <input.wav> <output.txt>
#   model: a WhisperKit model name such as base.en or large-v3-v20240930_turbo
#
# Install: brew install whisperkit-cli
# The CLI downloads the CoreML model from the argmaxinc/whisperkit-coreml repo
# on Hugging Face (no account needed) into bench/.cache/models/whisperkit.
# The first run of a model is slow because macOS compiles it for the Neural
# Engine. run_asr.sh does an untimed warm-up run first for that reason.
set -euo pipefail

model="$1"
input="$2"
output="$3"

bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
model_dir="$bench_dir/.cache/models/whisperkit"
report_dir="$(mktemp -d)"
trap 'rm -rf "$report_dir"' EXIT

whisperkit-cli transcribe \
  --audio-path "$input" \
  --model "$model" \
  --download-model-path "$model_dir" \
  --download-tokenizer-path "$model_dir" \
  --language en \
  --without-timestamps \
  --skip-special-tokens \
  --report --report-path "$report_dir" > /dev/null

# The report is a JSON file named after the audio file. Its "text" field
# holds the full transcript.
report="$report_dir/$(basename "${input%.*}").json"
python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["text"])' "$report" > "$output"
