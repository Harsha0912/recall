"""Pick the sherpa-onnx clustering threshold on a meeting we do not score.

Usage:
  uv run python tune_sherpa.py

With the threshold from the sherpa-onnx example (0.5), sherpa-onnx found 48
speakers in our four-person meeting. That says the threshold is wrong for
this audio, not that the library is bad. But picking a better threshold by
looking at the scored clip would flatter sherpa-onnx, because no other
diarizer gets tuned on the answers.

So this script tries several thresholds on the dev clip (AMI meeting ES2002a,
a different meeting with different people, see prepare_data.py) and picks the
one with the lowest DER there. run_diarization.sh then uses that threshold on
the scored clip. For the record, the script also scores every threshold on
the scored clip, but it never uses those numbers to choose.

It writes results/sherpa_threshold_sweep.json and .md. A run takes about 15
minutes, because each threshold runs the whole pipeline on 10 minutes of
audio twice.
"""

import json
import subprocess
import tempfile
from pathlib import Path

from score_der import load_rttm, score

BENCH_DIR = Path(__file__).resolve().parent
CLIPS_DIR = BENCH_DIR / ".cache" / "clips"
RESULTS_DIR = BENCH_DIR / "results"
THRESHOLDS = [0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2]
DEV_CLIP = "ami_dev_10min"
SCORED_CLIP = "ami_10min"


def diarize_and_score(clustering: str, clip: str) -> dict:
    """Run sherpa-onnx with one clustering setting on one clip and score it."""
    with tempfile.TemporaryDirectory() as folder:
        hypothesis_path = Path(folder) / "hypothesis.rttm"
        subprocess.run(
            [str(BENCH_DIR / "diarizers" / "sherpa_onnx.sh"), clustering,
             str(CLIPS_DIR / f"{clip}.wav"), str(hypothesis_path)],
            check=True,
        )
        reference = load_rttm(CLIPS_DIR / f"{clip}.rttm")
        hypothesis = load_rttm(hypothesis_path)
        return {
            "der": score(reference, hypothesis, skip_overlap=False)["der"],
            "der_without_overlap": score(reference, hypothesis, skip_overlap=True)["der"],
            "speakers_found": len(hypothesis.labels()),
            "speakers_real": len(reference.labels()),
        }


def main() -> None:
    rows = []
    for threshold in THRESHOLDS:
        clustering = f"threshold={threshold}"
        print(f"== {clustering}")
        rows.append({
            "threshold": threshold,
            "dev": diarize_and_score(clustering, DEV_CLIP),
            "scored": diarize_and_score(clustering, SCORED_CLIP),
        })

    best = min(rows, key=lambda row: row["dev"]["der"])
    summary = {"dev_clip": DEV_CLIP, "scored_clip": SCORED_CLIP,
               "picked_threshold": best["threshold"], "rows": rows}
    RESULTS_DIR.mkdir(exist_ok=True)
    (RESULTS_DIR / "sherpa_threshold_sweep.json").write_text(json.dumps(summary, indent=2) + "\n")

    lines = [
        f"sherpa-onnx clustering threshold sweep. Picked on {DEV_CLIP} (AMI ES2002a), "
        f"the lowest dev DER: threshold {best['threshold']}. The scored-clip columns "
        "are shown for the record and were not used to pick.",
        "",
        "| Threshold | Dev DER | Dev speakers (found / real) | Scored DER | "
        "Scored DER without overlap | Scored speakers (found / real) |",
        "|---|---|---|---|---|---|",
    ]
    for row in rows:
        dev, scored = row["dev"], row["scored"]
        lines.append(
            f"| {row['threshold']} | {dev['der']:.1%} | {dev['speakers_found']} / "
            f"{dev['speakers_real']} | {scored['der']:.1%} | {scored['der_without_overlap']:.1%} | "
            f"{scored['speakers_found']} / {scored['speakers_real']} |"
        )
    text = "\n".join(lines) + "\n"
    (RESULTS_DIR / "sherpa_threshold_sweep.md").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
