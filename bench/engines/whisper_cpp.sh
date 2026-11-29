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

# whisper.cpp runs with its default decoding settings, including timestamps.
# We used to pass -nt (no timestamps). That switches Whisper into a mode it
# handles badly on long audio: large-v3-turbo fell into a repetition loop
# (WER 73%) and, even with the loop fixed, dropped most of the last 30 second
# window. With timestamps on, whisper.cpp moves through the audio by the
# timestamps the model predicts, the way Whisper was trained. -otxt still
# writes plain text without timestamps. See "whisper.cpp settings" in
# README.md for the numbers.
#
# -np hides progress logs, -otxt writes <prefix>.txt.
# whisper-cli adds ".txt" itself, so we pass the output path without it.
whisper-cli --model "$model_file" --file "$input" --language en \
  -np -otxt --output-file "${output%.txt}" > /dev/null
