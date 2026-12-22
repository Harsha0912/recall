from copy import deepcopy
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))

from meeting_lab_score import (
    LENGTH, LIMITATIONS, ROUTES, TEST, TICK_MS, audio_cells, clock, expected_lines, references,
    require, score, summarize,
)
from score_search_day import unique


def correct(name, ref):
    audio = {route: sorted(t for stream, t in audio_cells(ref) if stream == route)
             for route in ROUTES}
    gaps = [[x * TICK_MS for x in ref.outage]] if ref.outage else []
    playback = []
    for t in audio["system"]:
        if playback and playback[-1][1] == t * TICK_MS:
            playback[-1][1] += TICK_MS
        else:
            playback.append([t * TICK_MS, (t + 1) * TICK_MS])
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
        for cue, times in (("Possible action", ref.actions), ("Possible decision", ref.decisions),
                           ("Possible question", ref.questions), ("Context", () if ref.actions else (4,))):
            if t in times:
                lines.append(f"- {cue} [{clock(t)} · {ROUTES[route]}] “{text}”")
    return dict(name=name, seed=ref.seed, ticks=ref.ticks, audio=audio, records=records,
                gaps=gaps, playback=playback,
                draft="\n".join(lines), clocks=[clock(t) for t in range(ref.ticks)], before=expected_lines(ref, ref.late),
                preview=expected_lines(ref), local=expected_lines(ref, mic_only=True), elapsedUS=1)


def validate_cases(cases, processing_us):
    refs = references()
    require([c["name"] for c in cases] == list(refs))
    for case, (name, ref) in zip(cases, refs.items()):
        metrics = case["metrics"]
        elapsed = case["processing_us"]
        require(type(elapsed) is int and elapsed > 0)
        baseline = score(name, ref, correct(name, ref))["metrics"]
        require(type(metrics) is dict and metrics.keys() == baseline.keys())
        require(metrics["owner_identification"] == "inconclusive")
        require(all(type(v) is int and v >= 0 for k, v in metrics.items()
                    if k != "owner_identification"))
        require(metrics["expected_turns"] == len(ref.turns))
        require(metrics["expected_audio_ms"] == len(audio_cells(ref)) * TICK_MS)
        require(metrics["missing_audio_ms"] <= metrics["expected_audio_ms"])
        require(metrics["interrupted_input_ms"] <= ref.ticks * TICK_MS)
        require(metrics["interruption_errors"] or
                metrics["interrupted_input_ms"] == baseline["interrupted_input_ms"])
        matched = len(ref.turns) - metrics["missing_turns"]
        require(0 <= metrics["ungrouped_turns"] <= matched)
        require(metrics["false_me_actions"] <= metrics["false_me"] <= matched)
        require(metrics["false_me_actions"] <= len(ref.actions))
        require(metrics["possible_actions"] + metrics["missing_actions"] - metrics["extra_actions"]
                == len(ref.actions))
        require(metrics["possible_names"] + metrics["missing_name_hints"] - metrics["wrong_name_hints"]
                == baseline["possible_names"])
        require(case == summarize(name, ref, metrics, elapsed))
        if case["status"] == "pass":
            require(metrics == baseline)
    require(type(processing_us) is int and processing_us == sum(c["processing_us"] for c in cases))
    return "fail" if any(c["status"] == "fail" for c in cases) else "pass"


def run_controls():
    passed = []
    refs = references()
    positive = []
    for name, ref in refs.items():
        result = score(name, ref, correct(name, ref))
        require(result["status"] == "pass" and result["usable_note_us"] == 1)
        require(result["metrics"]["ungrouped_turns"] == len(ref.uncertain))
        passed.append("positive." + name)
        positive.append(result)
    require(validate_cases(positive, len(refs)) == "pass")
    impossible = deepcopy(positive)
    metrics = dict(impossible[1]["metrics"], interruption_errors=1, interrupted_input_ms=99_999_999)
    impossible[1] = summarize("mixed", refs["mixed"], metrics, 1)
    try:
        validate_cases(impossible, len(refs))
    except ValueError:
        passed.append("receipt.impossible_gap")
    else:
        raise ValueError("impossible interruption accepted")
    for key in ("expected_turns", "expected_audio_ms", "interrupted_input_ms", "processing_us"):
        damaged = deepcopy(positive)
        if key != "processing_us":
            damaged[1]["metrics"][key] = 0
        try:
            validate_cases(damaged, 0 if key == "processing_us" else len(refs))
        except ValueError:
            passed.append("receipt." + key)
            continue
        raise ValueError("inconsistent totals accepted")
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
    reject("interruption_errors", lambda r: r.update(gaps=[]))
    reject("recovery_errors", lambda r: r.update(playback=[[0, ref.ticks * TICK_MS]]))
    reject("missing_turns", lambda r: r["records"].pop())
    reject("duplicate_turns", lambda r: r["records"].append(r["records"][0]))
    reject("unexpected_turns", replace(0, 0, "system"))
    reject("mistimed_ends", replace(2, 2, 6000))
    reject("speaker_swaps", relabel(1, "Speaker 2"))
    reject("false_me", relabel(0, "Me"))
    reject("false_me_actions", relabel(2, "Me"))
    conflicting = deepcopy(original)
    conflicting["records"].append(original["records"][2][:4] + ["Me", "Me"])
    first = score("mixed", ref, conflicting)
    conflicting["records"].reverse()
    require(first == score("mixed", ref, conflicting))
    require(first["status"] == "fail" and all(first["metrics"][key] == 1 for key in
            ("false_me", "false_me_actions", "duplicate_turns", "conflicting_labels")))
    passed.append("conflicting_labels")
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
    action = next(line for line in draft.splitlines() if "Possible action" in line)
    reject("missing_actions", lambda r: r.update(draft=draft.replace(action + "\n", "")))
    reject("extra_actions", lambda r: r.update(draft=draft + "\n" + action))
    reject("repeated_excerpts", lambda r: r.update(draft=draft + "\n" + draft.splitlines()[-1]))
    reject("unsupported_note_lines", lambda r: r.update(draft=draft.replace("instead.", "tomorrow.")))
    reject("false_owner_claims", lambda r: r.update(draft=draft.replace(action, action + " Owner: Linden")))
    reject("decision_errors", lambda r: r.update(draft=draft.replace("Possible question", "Possible decision")))
    reject("question_errors", lambda r: r.update(draft=draft.replace("Possible question", "Context")))
    try:
        score("mixed", ref, dict(original, clocks=original["clocks"][1:] + ["1:00:00 AM"]))
    except ValueError:
        passed.append("wrong_clocks")
    else:
        raise ValueError("wrong clocks accepted")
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
    elapsed = sum(c["processing_us"] for c in cases)
    status = validate_cases(cases, elapsed)
    return dict(lab="meeting", schema_version=1, controls=run_controls(), cases=cases,
                status=status, synthetic=True, driver=TEST, limitations=LIMITATIONS,
                processing_us=elapsed)


if __name__ == "__main__":
    try:
        print(json.dumps(grade(sys.stdin.buffer.read(512 * 1024 + 1)), separators=(",", ":")))
    except (ValueError, KeyError, IndexError, TypeError, RecursionError):
        sys.exit("Meeting evidence or grader controls failed.")
