#!/usr/bin/env bash
# Find who spoke when in a WAV file with sherpa-onnx (ONNX Runtime on the CPU).
#
# Usage: diarizers/sherpa_onnx.sh <clustering> <input.wav> <output.rttm>
#   clustering: threshold=<number> to let sherpa-onnx work out the number of
#   speakers (higher means fewer speakers), or speakers=<number> to tell it
#   the real count. See tune_sherpa.sh for how we picked the threshold.
#
# sherpa-onnx splits the audio into speech turns with the pyannote
# segmentation 3.0 model, turns each turn into a voice fingerprint with the
# embedding model, then groups similar fingerprints into speakers. Both models
# download once from the k2-fsa GitHub releases. No account is needed.
set -euo pipefail

clustering="$1"
input="$2"
output="$3"
# The WeSpeaker ResNet34 model trained on VoxCeleb, from the k2-fsa
# "speaker-recongition-models" release.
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

if [[ ! -f "$segmentation_dir/model.onnx" ]]; then
  curl -fsSL --retry 5 -o "$models_dir/segmentation.tar.bz2" \
    "$releases/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2"
  tar xjf "$models_dir/segmentation.tar.bz2" -C "$models_dir"
  rm "$models_dir/segmentation.tar.bz2"
fi

# The release tag really is spelled "recongition" upstream.
if [[ ! -f "$models_dir/$embedding_model" ]]; then
  curl -fsSL --retry 5 -o "$models_dir/$embedding_model" \
    "$releases/speaker-recongition-models/$embedding_model"
fi

"$bench_dir/.venv/bin/python" "$bench_dir/diarizers/sherpa_onnx_diarize.py" \
  --segmentation "$segmentation_dir/model.onnx" \
  --embedding "$models_dir/$embedding_model" \
  "${clustering_args[@]}" \
  "$input" "$output"
