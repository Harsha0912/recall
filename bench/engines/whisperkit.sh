#!/usr/bin/env bash
set -euo pipefail

model="$1"
input="$2"
output="$3"

bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
model_dir="$bench_dir/.cache/models/whisperkit"
report_dir="$(mktemp -d)"
trap 'rm -rf "$report_dir"' EXIT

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

report="$report_dir/$(basename "${input%.*}").json"
python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["text"])' "$report" > "$output"
