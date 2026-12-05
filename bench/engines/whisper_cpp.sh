#!/usr/bin/env bash
set -euo pipefail

model="$1"
input="$2"
output="$3"

bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
model_dir="$bench_dir/.cache/models/whisper_cpp"
model_file="$model_dir/ggml-$model.bin"

if [[ ! -f "$model_file" ]]; then
  mkdir -p "$model_dir"
  curl --fail --location --retry 5 --output "$model_file.part" \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$model.bin"
  mv "$model_file.part" "$model_file"
fi

whisper-cli --model "$model_file" --file "$input" --language en \
  -np -otxt --output-file "${output%.txt}" > /dev/null
