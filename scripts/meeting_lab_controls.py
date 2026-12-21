from copy import deepcopy
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))

from meeting_lab_score import (
    LENGTH, LIMITATIONS, ROUTES, TEST, TICK_MS, audio_cells, expected_lines, references,
    require, score, stamp,
)
from score_search_day import unique


def correct(name, ref):
    audio = {route: sorted(t for stream, t in audio_cells(ref) if stream == route)
             for route in ROUTES}
    records = []
    lines = [
        "Includes unverified Calendar suggestions, possibly edited.",
        f"Invited labels (attendance and speakers unverified): {ref.invited}",
        "Unverified excerpts for review. English cues may miss other languages.",
    ]
    for t, route, person, text in ref.turns:
        label = {"self": "Me", "guest": "Speaker 6", "other": "Speaker 2",
                 "second": "Speaker 4"}.get(person, "Speaker 7")
        if t in ref.uncertain:
            label = ""
        display = label + (f" (possibly {person})" if person in ("Piper", "Rowan") else "")
        records.append([route, t * TICK_MS, (t + LENGTH) * TICK_MS, text, label, display])
        if t in ref.actions or (not ref.actions and len(lines) == 3):
            cue = "Possible action" if t in ref.actions else "Context"
            lines.append(f"- {cue} [{stamp(t)} · {ROUTES[route]}] “{text}”")
    return dict(name=name, seed=ref.seed, ticks=ref.ticks, audio=audio, records=records,
                draft="\n".join(lines), before=expected_lines(ref, ref.late),
                preview=expected_lines(ref), local=expected_lines(ref, mic_only=True), elapsedUS=1)


def run_controls():
    passed = []
    refs = references()
    for name, ref in refs.items():
        result = score(name, ref, correct(name, ref))
        require(result["status"] == "pass" and result["usable_note_us"] == 1)
        require(result["metrics"]["ungrouped_turns"] == len(ref.uncertain))
        passed.append("positive." + name)
    ref = refs["mixed"]
    original = correct("mixed", ref)

    def reject(key, change, source=original):
        row = deepcopy(source)
        change(row)
        result = score(row["name"], refs[row["name"]], row)
        require(result["status"] == "fail" and key in result["failures"])
        passed.append(key)

    def replace(line, field, value):
        def change(row):
            row["records"][line][field] = value
        return change

    def relabel(line, label):
        return replace(line, slice(4, 6), [label, label])

    reject("missing_audio_ms", lambda r: r["audio"]["system"].pop())
    reject("duplicate_audio_ms", lambda r: r["audio"]["mic"].append(4))
    reject("unexpected_audio_ms", lambda r: r["audio"]["system"].append(41))
    reject("missing_turns", lambda r: r["records"].pop())
    reject("duplicate_turns", lambda r: r["records"].append(r["records"][0]))
    reject("unexpected_turns", replace(0, 0, "system"))
    reject("mistimed_ends", replace(2, 2, 6000))
    reject("speaker_swaps", relabel(1, "Speaker 2"))
    reject("false_me", relabel(0, "Me"))
    reject("false_me_actions", relabel(2, "Me"))
    reject("missed_me", relabel(6, "Speaker 8"))
    reject("assigned_without_turn", relabel(5, "Me"))
    reject("wrong_name_hints", replace(0, 5, "Speaker 6 (possibly Linden)"))
    reject("missing_name_hints", replace(1, 5, "Speaker 7"))

    def abstain(row):
        for record in row["records"]:
            record[4:] = ["", ""]

    reject("missed_groups", abstain)
    reject("before_errors", lambda r: r["before"].append(r["preview"][-1]), correct("pair", refs["pair"]))
    reject("preview_errors", lambda r: r["preview"].pop())
    reject("mic_preview_errors", lambda r: r["local"].append(r["preview"][1]))
    draft = original["draft"]
    reject("unverified_header_errors", lambda r: r.update(draft=draft.replace("unverified", "verified")))
    reject("empty_note", lambda r: r.update(draft=""))
    reject("missing_actions", lambda r: r.update(draft=draft.rsplit("\n", 1)[0]))
    reject("extra_actions", lambda r: r.update(draft=draft + "\n" + draft.splitlines()[-1]))
    reject("repeated_excerpts", lambda r: r.update(draft=draft + "\n" + draft.splitlines()[-1]))
    reject("unsupported_note_lines", lambda r: r.update(draft=draft.replace("instead.", "tomorrow.")))
    reject("false_owner_claims", lambda r: r.update(draft=draft + "\nOwner: Linden"))
    for value in (None, -1, True):
        try:
            score("mixed", ref, dict(original, elapsedUS=value))
        except ValueError:
            continue
        raise ValueError("missing or invalid timing accepted")
    passed.append("invalid_timing")
    return dict(status="pass", count=len(passed), passed=passed)


def grade(data):
    require(0 < len(data) <= 512 * 1024)
    rows = [json.loads(line, object_pairs_hook=unique) for line in data.splitlines()]
    refs = references()
    require([r["name"] for r in rows] == list(refs))
    cases = [score(r["name"], refs[r["name"]], r) for r in rows]
    status = "fail" if any(c["status"] == "fail" for c in cases) else "pass"
    return dict(lab="meeting", schema_version=1, controls=run_controls(), cases=cases,
                status=status, synthetic=True, driver=TEST, limitations=LIMITATIONS,
                processing_us=sum(c["processing_us"] for c in cases))


if __name__ == "__main__":
    try:
        print(json.dumps(grade(sys.stdin.buffer.read(512 * 1024 + 1)), separators=(",", ":")))
    except (ValueError, KeyError, IndexError, TypeError, RecursionError):
        sys.exit("Meeting evidence or grader controls failed.")
