from lab_cases import IDS, SWIFT, expected
from lab_evidence import (
    Inconclusive, controls, document, meeting_score, require, restore_score, search_score,
    swift_report, swift_results, witness,
)


APP = {key: n for key, n in expected(SWIFT).items() if IDS[key].startswith("RecallAppTests.")}
CORE = {key: n for key, n in expected(SWIFT).items() if key not in APP}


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
    results = {
        **swift_results(0, core, CORE, other_group=APP),
        **swift_results(0, app, APP, other_group=CORE),
    }
    require(not any(s.lstrip().startswith(("SEARCH_MEMORY", "MEETING_LAB")) for s in core.splitlines())
            and not any(s.lstrip().startswith("RELIABILITY") for s in app.splitlines()),
            "marker in wrong Swift group")
    restore = restore_score(witness(core, "RELIABILITY"))
    scores = search_records(app)
    return {
        "kind": "CI observations requiring independent source and job verification",
        "swift": {name: swift_report(name, results) for name in SWIFT},
        "restore_controls": controls(),
        "reliability": restore,
        "meeting": meeting_score(app),
        "search": scores["base"],
        "held_search": scores.get("held"),
    }
