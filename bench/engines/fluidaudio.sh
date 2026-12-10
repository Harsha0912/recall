#!/usr/bin/env bash
# Transcribe a WAV file with Parakeet through FluidAudio (CoreML on the Neural Engine).
#
# Usage: engines/fluidaudio.sh <model> <input.wav> <output.txt>
#   model: a Parakeet version FluidAudio knows, such as v2 (English) or v3
#
# FluidAudio is a Swift package, not a Homebrew formula, so the first run
# clones a pinned release into bench/.cache/src and builds its command line
# tool. That needs Xcode and takes a few minutes once. The CoreML models
# download from the FluidInference repos on Hugging Face (no account needed).
set -euo pipefail

model="$1"
input="$2"
output="$3"

fluidaudio_version="v0.18.3"
bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$bench_dir/.cache/src/FluidAudio-$fluidaudio_version"
cli="$source_dir/.build/release/fluidaudiocli"
# FluidAudio saves the model in the parent of this path, in a folder named
# after its Hugging Face repo. Using that same name keeps the path honest.
model_dir="$bench_dir/.cache/models/fluidaudio/parakeet-tdt-0.6b-$model"

if [[ ! -x "$cli" ]]; then
  if [[ ! -d "$source_dir" ]]; then
    git clone --quiet --depth 1 --branch "$fluidaudio_version" \
      https://github.com/FluidInference/FluidAudio.git "$source_dir"
  fi
  swift build --package-path "$source_dir" -c release --product fluidaudiocli >&2
fi

json_file="$(mktemp)"
trap 'rm -f "$json_file"' EXIT

"$cli" transcribe "$input" \
  --model-version "$model" \
  --model-dir "$model_dir" \
  --output-json "$json_file" > /dev/null

python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["text"])' "$json_file" > "$output"
