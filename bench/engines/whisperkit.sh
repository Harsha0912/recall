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

# Once the model is on disk we point at it directly. Otherwise the CLI asks
# Hugging Face for the model on every run, and that network wait would count
# as transcription time.
local_model="$model_dir/models/argmaxinc/whisperkit-coreml/openai_whisper-$model"
if [[ -d "$local_model" ]]; then
  model_args=(--model-path "$local_model")
else
  model_args=(--model "$model" --download-model-path "$model_dir")
fi

whisperkit-cli transcribe \
  --audio-path "$input" \
  "${model_args[@]}" \
  --download-tokenizer-path "$model_dir" \
  --language en \
  --skip-special-tokens \
  --report --report-path "$report_dir" > /dev/null

# Timestamps stay on (the WhisperKit default), the same as whisper.cpp, so
# both Whisper runners decode long audio the way Whisper was trained.
# --skip-special-tokens keeps the timestamp tokens out of the text.
#
# The report is a JSON file named after the audio file. Its "text" field
# holds the full transcript.
report="$report_dir/$(basename "${input%.*}").json"
python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["text"])' "$report" > "$output"
