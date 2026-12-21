import re

from lab_cases import CI_LABS, IDS, expected
from lab_evidence import (
    ARGUMENTS, Inconclusive, controls, document, meeting_score, require, restore_score, search_score,
    swift_report, swift_results, witness,
)


APP = {key: n for key, n in expected(CI_LABS).items() if IDS[key].startswith("RecallAppTests.")}
CORE = {key: n for key, n in expected(CI_LABS).items() if key not in APP}


def group_results(output, tests, other, rejoined):
    lines = output.splitlines()
    notices = {line for line in lines if re.fullmatch(r"[A-Z][A-Za-z .,'-]{15,511}\.", line)
               and not line.startswith(("Test ", "Suite ", "Passing "))}
    word = "started."
    for i, tail in enumerate(lines):
        if not i or not 2 <= len(tail) < len(word) or not word.endswith(tail):
            continue
        before, fragment, notice = lines[i - 1].rpartition(" " + word[:-len(tail)])
        if notice not in notices or not fragment:
            continue
        joined = before + fragment + tail
        case = ARGUMENTS.fullmatch(joined.removeprefix("◇ "))
        if case and case[3] in tests:
            lines[i - 1], lines[i] = joined, notice
            rejoined.append(case[3])
    return swift_results(0, "\n".join(lines), tests, other_group=other)


def search_records(app):
    try:
        from score_search_memory import grade
    except ImportError:
        raise Inconclusive("search grader unavailable") from None
    scores = {}
    for line in app.splitlines():
        if not line.lstrip().startswith("SEARCH_MEMORY"):
            continue
        split = document(witness(line, "SEARCH_MEMORY")).get("split")
        require(split in ("base", "held") and split not in scores, "wrong or duplicate search split")
        graded = grade((line + "\n").encode(), split)
        scores[split] = search_score(None, graded, split)
    require("base" in scores, "missing base search record")
    return scores


def extract(core, app):
    require(all(type(text) is str and 0 < len(text) <= 32 * 1024 * 1024 for text in (core, app)),
            "missing or oversized CI output")
    rejoined = []
    results = {**group_results(core, CORE, APP, rejoined), **group_results(app, APP, CORE, rejoined)}
    require(not any(s.lstrip().startswith(("SEARCH_MEMORY", "MEETING_LAB")) for s in core.splitlines())
            and not any(s.lstrip().startswith("RELIABILITY") for s in app.splitlines()),
            "marker in wrong Swift group")
    restore = restore_score(witness(core, "RELIABILITY"))
    scores = search_records(app)
    return {
        "kind": "CI observations requiring independent source and job verification",
        "rejoined_case_starts": rejoined,
        "swift": {name: swift_report(name, results) for name in CI_LABS},
        "restore_controls": controls(),
        "reliability": restore,
        "meeting": meeting_score(app),
        "search": scores["base"],
        "held_search": scores.get("held"),
    }
