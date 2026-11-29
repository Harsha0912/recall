"""Turn the JSON that `fluidaudiocli process` writes into an RTTM file.

Usage:
  python diarizers/fluidaudio_to_rttm.py <fluidaudio.json> <input.wav> <output.rttm>

FluidAudio lists segments with startTimeSeconds, endTimeSeconds and
speakerId. We keep only those three fields.
"""

import argparse
import json
from pathlib import Path

from rttm import write_rttm


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("json_file", type=Path)
    parser.add_argument("input", type=Path, help="the WAV file, used to name the RTTM file id")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    segments = json.loads(args.json_file.read_text())["segments"]
    turns = [
        (segment["startTimeSeconds"], segment["endTimeSeconds"], segment["speakerId"])
        for segment in segments
    ]
    write_rttm(args.output, args.input.stem, turns)


if __name__ == "__main__":
    main()
