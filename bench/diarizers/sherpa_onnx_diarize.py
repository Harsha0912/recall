"""Run sherpa-onnx offline speaker diarization and write an RTTM file.

Usage:
  python diarizers/sherpa_onnx_diarize.py --segmentation seg.onnx \
      --embedding emb.onnx [--threshold 0.5 | --speakers 4] <input.wav> <output.rttm>

diarizers/sherpa_onnx.sh downloads the models and calls this script. Apart
from the clustering, the settings match the sherpa-onnx Python example.

Clustering decides how many speakers there are. With --threshold, two voice
fingerprints whose distance is below the threshold go into the same speaker,
so a higher threshold gives fewer speakers. The example uses 0.5, which found
48 speakers in our four-person meeting. tune_sherpa.sh picks a threshold on a
different meeting. With --speakers, sherpa-onnx is told the real number of
speakers instead. Recall will not know that, so that row is only a reference.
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


def make_diarizer(
    segmentation: Path, embedding: Path, threshold: float, speakers: int
) -> sherpa_onnx.OfflineSpeakerDiarization:
    config = sherpa_onnx.OfflineSpeakerDiarizationConfig(
        segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
            pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(
                model=str(segmentation)
            ),
        ),
        embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(embedding)),
        # num_clusters -1 means "work out how many speakers there are" using
        # the threshold.
        clustering=sherpa_onnx.FastClusteringConfig(num_clusters=speakers, threshold=threshold),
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
    parser.add_argument("--threshold", type=float, default=0.5, help="clustering threshold")
    parser.add_argument("--speakers", type=int, default=-1, help="known speaker count, -1 if unknown")
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    diarizer = make_diarizer(args.segmentation, args.embedding, args.threshold, args.speakers)
    samples, sample_rate = read_wav(args.input)
    if sample_rate != diarizer.sample_rate:
        raise SystemExit(f"expected {diarizer.sample_rate} Hz audio, got {sample_rate} Hz")

    result = diarizer.process(samples).sort_by_start_time()
    turns = [(turn.start, turn.end, f"spk{turn.speaker}") for turn in result]
    write_rttm(args.output, args.input.stem, turns)


if __name__ == "__main__":
    main()
