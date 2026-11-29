"""Score a diarization result against the reference with DER.

Usage:
  uv run python score_der.py <reference.rttm> <hypothesis.rttm> [--json out.json]

DER (diarization error rate) is the share of speech time that was labelled
wrong. It adds up three kinds of mistakes:
  miss         someone spoke, but the system heard nobody
  false alarm  the system heard a speaker during silence
  confusion    the system heard speech but gave it to the wrong speaker

Speaker names never have to match. The scorer pairs each system speaker with
the reference speaker it overlaps most, then counts errors.

We use the usual settings for AMI: a 0.25 second collar (the quarter second
on each side of every reference boundary is not scored, because even human
annotators disagree there) and two variants:
  with overlap     every second of speech counts, including people talking
                   over each other
  without overlap  seconds where two or more people speak are not scored
"""

import argparse
import json
from pathlib import Path

from pyannote.core import Annotation, Segment, Timeline
from pyannote.metrics.diarization import DiarizationErrorRate

COLLAR_SECONDS = 0.25


def load_rttm(path: Path) -> Annotation:
    """Read every SPEAKER line of an RTTM file into a pyannote Annotation."""
    annotation = Annotation()
    for line in path.read_text().splitlines():
        fields = line.split()
        if not fields or fields[0] != "SPEAKER":
            continue
        start, duration, speaker = float(fields[3]), float(fields[4]), fields[7]
        annotation[Segment(start, start + duration)] = speaker
    return annotation


def score(reference: Annotation, hypothesis: Annotation, skip_overlap: bool) -> dict:
    """Return DER and its three parts, each as a share of scored speech time."""
    metric = DiarizationErrorRate(collar=COLLAR_SECONDS, skip_overlap=skip_overlap)
    # Score from the start of the clip to the last turn in either file.
    # Saying so up front keeps pyannote from guessing and printing a warning.
    end = max(reference.get_timeline().extent().end, hypothesis.get_timeline().extent().end)
    scored_region = Timeline([Segment(0, end)])
    detail = metric(reference, hypothesis, uem=scored_region, detailed=True)
    total = detail["total"] or 1.0
    return {
        "der": round(detail["diarization error rate"], 4),
        "miss": round(detail["missed detection"] / total, 4),
        "false_alarm": round(detail["false alarm"] / total, 4),
        "confusion": round(detail["confusion"] / total, 4),
        "scored_seconds": round(detail["total"], 2),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("reference", type=Path)
    parser.add_argument("hypothesis", type=Path)
    parser.add_argument("--json", type=Path, help="also write the numbers to this file")
    args = parser.parse_args()

    reference = load_rttm(args.reference)
    hypothesis = load_rttm(args.hypothesis)
    result = {
        "collar_seconds": COLLAR_SECONDS,
        "reference_speakers": len(reference.labels()),
        "hypothesis_speakers": len(hypothesis.labels()),
        "with_overlap": score(reference, hypothesis, skip_overlap=False),
        "without_overlap": score(reference, hypothesis, skip_overlap=True),
    }

    for name in ("with_overlap", "without_overlap"):
        part = result[name]
        print(
            f"DER {part['der']:.2%} {name.replace('_', ' ')}  (miss {part['miss']:.2%}, "
            f"false alarm {part['false_alarm']:.2%}, confusion {part['confusion']:.2%})"
        )
    print(f"speakers: {result['reference_speakers']} in reference, "
          f"{result['hypothesis_speakers']} found")

    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
