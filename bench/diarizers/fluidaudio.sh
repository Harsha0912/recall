#!/usr/bin/env bash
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
