#!/usr/bin/env bash
set -euo pipefail

model="$1"
input="$2"
output="$3"

fluidaudio_version="v0.18.3"
bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$bench_dir/.cache/src/FluidAudio-$fluidaudio_version"
cli="$source_dir/.build/release/fluidaudiocli"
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
