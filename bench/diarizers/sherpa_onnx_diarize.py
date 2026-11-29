"""Run sherpa-onnx offline speaker diarization and write an RTTM file.

Usage:
  python diarizers/sherpa_onnx_diarize.py --segmentation seg.onnx \
      --embedding emb.onnx <input.wav> <output.rttm>

diarizers/sherpa_onnx.sh downloads the models and calls this script. The
settings match the sherpa-onnx Python example, so this measures the library
as a new user would first meet it, without tuning.
"""

import argparse
import wave
from pathlib import Path

import numpy as np
import sherpa_onnx

from rttm import write_rttm


def read_wav(path: Path) -> tuple[np.ndarray, int]:
    """Read a 16-bit mono WAV into floats between -1 and 1."""
    with wave.open(str(path)) as audio:
        if audio.getnchannels() != 1 or audio.getsampwidth() != 2:
            raise SystemExit(f"{path} must be 16-bit mono (prepare_data.py writes it that way)")
        frames = audio.readframes(audio.getnframes())
        samples = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768
        return samples, audio.getframerate()


def make_diarizer(segmentation: Path, embedding: Path) -> sherpa_onnx.OfflineSpeakerDiarization:
    config = sherpa_onnx.OfflineSpeakerDiarizationConfig(
        segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
            pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(
                model=str(segmentation)
            ),
        ),
        embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(embedding)),
        # -1 means "work out how many speakers there are". Recall will not know
        # the speaker count ahead of time, so the benchmark does not either.
        clustering=sherpa_onnx.FastClusteringConfig(num_clusters=-1, threshold=0.5),
        min_duration_on=0.3,
        min_duration_off=0.5,
    )
    if not config.validate():
        raise SystemExit("sherpa-onnx rejected the config, check the model paths")
    return sherpa_onnx.OfflineSpeakerDiarization(config)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--segmentation", required=True, type=Path)
    parser.add_argument("--embedding", required=True, type=Path)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    diarizer = make_diarizer(args.segmentation, args.embedding)
    samples, sample_rate = read_wav(args.input)
    if sample_rate != diarizer.sample_rate:
        raise SystemExit(f"expected {diarizer.sample_rate} Hz audio, got {sample_rate} Hz")

    result = diarizer.process(samples).sort_by_start_time()
    turns = [(turn.start, turn.end, f"spk{turn.speaker}") for turn in result]
    write_rttm(args.output, args.input.stem, turns)


if __name__ == "__main__":
    main()
