#!/usr/bin/env bash
set -euo pipefail

model="$1"
input="$2"
output="$3"

bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
export HF_HOME="$bench_dir/.cache/huggingface"
if [[ -d "$HF_HOME/hub/models--${model//\//--}" ]]; then
  export HF_HUB_OFFLINE=1
fi
out_dir="$(mktemp -d)"
trap 'rm -rf "$out_dir"' EXIT

"$bench_dir/.venv/bin/parakeet-mlx" "$input" \
  --model "$model" \
  --output-format txt \
  --output-dir "$out_dir" > /dev/null

mv "$out_dir/$(basename "${input%.*}").txt" "$output"
