"""Score a hypothesis transcript against the reference with word error rate.

Usage:
  uv run python score_wer.py <reference.txt> <hypothesis.txt> [--words ref.words.tsv] [--json out.json]

WER = (substitutions + deletions + insertions) / words in the reference.
Lower is better. 0.10 means about one word in ten is wrong.

Before comparing, both texts go through the English normalizer from OpenAI's
Whisper project. It lowercases, removes punctuation, spells numbers the same
way, unifies British and American spelling, and drops filler words such as
"um" and "uh". Without it an engine that writes "Okay." would lose points
against a reference that says "okay", which is not a real mistake.

With --words (the <clip>.words.tsv file prepare_data.py writes) it also
splits the errors in two: WER on words said while nobody else was talking,
and WER on words said while someone else talked at the same moment. That
second number shows how much of the WER comes from people talking over each
other. It is a help for reading the main WER, not a replacement for it:
  - Each reference word is normalized on its own here, so a number such as
    "twenty five euros" counts as three words instead of one. That is why
    the word counts add up to a little more than the main WER's count.
  - An inserted word belongs to no reference word, so we count it against
    the reference word just before it.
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


def score_by_overlap(words_tsv: str, hypothesis_text: str) -> dict:
    """Return WER on words said alone and on words said over someone else."""
    reference_words = []
    overlapped = []
    for line in words_tsv.splitlines()[1:]:
        start, end, speaker, flag, word = line.split("\t")
        # One AMI word can become zero words ("um") or several ("20th").
        for normalized_word in normalize(word).split():
            reference_words.append(normalized_word)
            overlapped.append(flag == "1")

    result = jiwer.process_words(" ".join(reference_words), normalize(hypothesis_text))
    errors = {True: 0, False: 0}
    for chunk in result.alignments[0]:
        if chunk.type in ("substitute", "delete"):
            for index in range(chunk.ref_start_idx, chunk.ref_end_idx):
                errors[overlapped[index]] += 1
        elif chunk.type == "insert":
            word_before = max(chunk.ref_start_idx - 1, 0)
            errors[overlapped[word_before]] += chunk.hyp_end_idx - chunk.hyp_start_idx

    scores = {}
    for name, flag in (("outside_overlap", False), ("in_overlap", True)):
        count = overlapped.count(flag)
        scores[f"words_{name}"] = count
        scores[f"wer_{name}"] = round(errors[flag] / count, 4) if count else None
    return scores


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("reference", type=Path)
    parser.add_argument("hypothesis", type=Path)
    parser.add_argument("--words", type=Path, help="the clip's .words.tsv, to split WER by overlap")
    parser.add_argument("--json", type=Path, help="also write the scores here")
    args = parser.parse_args()

    scores = score(args.reference.read_text(), args.hypothesis.read_text())
    if args.words:
        scores.update(score_by_overlap(args.words.read_text(), args.hypothesis.read_text()))
    print(
        f"WER {scores['wer']:.2%}  "
        f"(substitutions {scores['substitutions']}, "
        f"deletions {scores['deletions']}, "
        f"insertions {scores['insertions']}, "
        f"reference words {scores['reference_words']})"
    )
    for name in ("outside_overlap", "in_overlap"):
        if scores.get(f"wer_{name}") is not None:
            print(f"WER {scores[f'wer_{name}']:.2%} {name.replace('_', ' ')} "
                  f"({scores[f'words_{name}']} words)")
    if args.json:
        args.json.write_text(json.dumps(scores, indent=2) + "\n")


if __name__ == "__main__":
    main()
