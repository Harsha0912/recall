#!/usr/bin/env bash
# Transcribe a WAV file with Parakeet on Apple's MLX framework (runs on the GPU).
#
# Usage: engines/parakeet_mlx.sh <model> <input.wav> <output.txt>
#   model: a Hugging Face repo such as mlx-community/parakeet-tdt-0.6b-v2
#
# Install: run_asr.sh runs "uv sync --all-groups", which installs the pinned
# parakeet-mlx package into bench/.venv. Models download from Hugging Face
# (no account needed) into bench/.cache/huggingface.
set -euo pipefail

model="$1"
input="$2"
output="$3"

bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
export HF_HOME="$bench_dir/.cache/huggingface"
# After the first download, stay offline so a network check against Hugging
# Face never counts as transcription time.
if [[ -d "$HF_HOME/hub/models--${model//\//--}" ]]; then
  export HF_HUB_OFFLINE=1
fi
out_dir="$(mktemp -d)"
trap 'rm -rf "$out_dir"' EXIT

# We call the program inside .venv directly instead of "uv run" so that uv's
# own start-up time does not count toward the engine's speed.
"$bench_dir/.venv/bin/parakeet-mlx" "$input" \
  --model "$model" \
  --output-format txt \
  --output-dir "$out_dir" > /dev/null

mv "$out_dir/$(basename "${input%.*}").txt" "$output"
