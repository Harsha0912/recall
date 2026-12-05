#!/usr/bin/env bash
set -euo pipefail

clustering="$1"
input="$2"
output="$3"
embedding_model="wespeaker_en_voxceleb_resnet34_LM.onnx"

case "$clustering" in
  threshold=*) clustering_args=(--threshold "${clustering#threshold=}") ;;
  speakers=*) clustering_args=(--speakers "${clustering#speakers=}") ;;
  *) echo "clustering must be threshold=<number> or speakers=<number>" >&2; exit 2 ;;
esac

bench_dir="$(cd "$(dirname "$0")/.." && pwd)"
models_dir="$bench_dir/.cache/models/sherpa-onnx"
releases="https://github.com/k2-fsa/sherpa-onnx/releases/download"
segmentation_dir="$models_dir/sherpa-onnx-pyannote-segmentation-3-0"
mkdir -p "$models_dir"

# Download and unpack into .part paths, then move into place, so a run that
# stops halfway never leaves a model that the check below takes as complete.
if [[ ! -f "$segmentation_dir/model.onnx" ]]; then
  curl -fsSL --retry 5 -o "$models_dir/segmentation.tar.bz2.part" \
    "$releases/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2"
  rm -rf "$models_dir/unpack.part" "$segmentation_dir"
  mkdir "$models_dir/unpack.part"
  tar xjf "$models_dir/segmentation.tar.bz2.part" -C "$models_dir/unpack.part"
  mv "$models_dir/unpack.part/$(basename "$segmentation_dir")" "$segmentation_dir"
  rm -rf "$models_dir/unpack.part" "$models_dir/segmentation.tar.bz2.part"
fi

if [[ ! -f "$models_dir/$embedding_model" ]]; then
  curl -fsSL --retry 5 -o "$models_dir/$embedding_model.part" \
    "$releases/speaker-recongition-models/$embedding_model"
  mv "$models_dir/$embedding_model.part" "$models_dir/$embedding_model"
fi

"$bench_dir/.venv/bin/python" "$bench_dir/diarizers/sherpa_onnx_diarize.py" \
  --segmentation "$segmentation_dir/model.onnx" \
  --embedding "$models_dir/$embedding_model" \
  "${clustering_args[@]}" \
  "$input" "$output"
