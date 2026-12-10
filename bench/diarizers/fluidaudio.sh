#!/usr/bin/env bash
# Find who spoke when in a WAV file with FluidAudio (CoreML on the Neural Engine).
#
# Usage: diarizers/fluidaudio.sh <mode> <input.wav> <output.rttm>
#   mode: offline (pyannote segmentation, WeSpeaker embeddings, VBx
#         clustering over the whole file) or streaming (the same models on
#         10 second chunks, the way a live recorder would see audio)
#
# This reuses the FluidAudio command line tool that engines/fluidaudio.sh
# builds, so the first run may take a few minutes to build it. FluidAudio
# downloads the diarization models from the FluidInference repos on Hugging
# Face (no account needed) into ~/Library/Application Support/FluidAudio,
# because its "process" command has no option to put them elsewhere.
set -euo pipefail

mode="$1"
input="$2"
output="$3"

fluidaudio_version="v0.18.3"
bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$bench_dir/.cache/src/FluidAudio-$fluidaudio_version"
cli="$source_dir/.build/release/fluidaudiocli"

if [[ ! -x "$cli" ]]; then
  if [[ ! -d "$source_dir" ]]; then
    git clone --quiet --depth 1 --branch "$fluidaudio_version" \
      https://github.com/FluidInference/FluidAudio.git "$source_dir"
  fi
  swift build --package-path "$source_dir" -c release --product fluidaudiocli >&2
fi

json_file="$(mktemp)"
trap 'rm -f "$json_file"' EXIT

"$cli" process "$input" --mode "$mode" --output "$json_file" > /dev/null 2>&1

"$bench_dir/.venv/bin/python" "$bench_dir/diarizers/fluidaudio_to_rttm.py" \
  "$json_file" "$input" "$output"
