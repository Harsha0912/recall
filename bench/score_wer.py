"""Score a hypothesis transcript against the reference with word error rate.

Usage:
  uv run python score_wer.py <reference.txt> <hypothesis.txt> [--json out.json]

WER = (substitutions + deletions + insertions) / words in the reference.
Lower is better. 0.10 means about one word in ten is wrong.

Before comparing, both texts go through the English normalizer from OpenAI's
Whisper project. It lowercases, removes punctuation, spells numbers the same
way, unifies British and American spelling, and drops filler words such as
"um" and "uh". Without it an engine that writes "Okay." would lose points
against a reference that says "okay", which is not a real mistake.
"""

import argparse
import json
from pathlib import Path

import jiwer
from whisper_normalizer.english import EnglishTextNormalizer

normalize = EnglishTextNormalizer()


def score(reference_text: str, hypothesis_text: str) -> dict:
    """Return WER and the error counts after normalizing both texts."""
    reference = normalize(reference_text)
    hypothesis = normalize(hypothesis_text)
    result = jiwer.process_words(reference, hypothesis)
    return {
        "wer": round(result.wer, 4),
        "substitutions": result.substitutions,
        "deletions": result.deletions,
        "insertions": result.insertions,
        "reference_words": result.hits + result.substitutions + result.deletions,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("reference", type=Path)
    parser.add_argument("hypothesis", type=Path)
    parser.add_argument("--json", type=Path, help="also write the scores here")
    args = parser.parse_args()

    scores = score(args.reference.read_text(), args.hypothesis.read_text())
    print(
        f"WER {scores['wer']:.2%}  "
        f"(substitutions {scores['substitutions']}, "
        f"deletions {scores['deletions']}, "
        f"insertions {scores['insertions']}, "
        f"reference words {scores['reference_words']})"
    )
    if args.json:
        args.json.write_text(json.dumps(scores, indent=2) + "\n")


if __name__ == "__main__":
    main()
