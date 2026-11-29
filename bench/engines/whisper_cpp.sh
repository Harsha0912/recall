#!/usr/bin/env bash
# Transcribe a WAV file with whisper.cpp (Homebrew build, runs on the GPU via Metal).
#
# Usage: engines/whisper_cpp.sh <model> <input.wav> <output.txt>
#   model: a whisper.cpp model name such as base.en, small.en or large-v3-turbo
#
# Install: brew install whisper-cpp
# The model file comes from the official whisper.cpp repo on Hugging Face
# (no account needed) and is kept in bench/.cache/models/whisper_cpp.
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

# --max-context 0 stops whisper.cpp from feeding the text it already wrote
# back in as a prompt for the next 30 second window. With that prompt,
# large-v3-turbo got stuck repeating one sentence for the second half of the
# 10 minute clip (WER 73%). Without it, nothing repeats. A recorder that runs
# all day needs this most, because one bad window would otherwise poison every
# window after it. See "whisper.cpp settings" in README.md for the numbers.
# Every other decoding setting stays at the whisper.cpp default.
#
# -nt drops timestamps, -np hides progress logs, -otxt writes <prefix>.txt.
# whisper-cli adds ".txt" itself, so we pass the output path without it.
whisper-cli --model "$model_file" --file "$input" --language en \
  --max-context 0 \
  -nt -np -otxt --output-file "${output%.txt}" > /dev/null
