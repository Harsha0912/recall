from lab_cases import ONBOARDING, SWIFT, expected
from lab_evidence import (
    Inconclusive, controls, document, meeting_score, require, restore_score, search_score,
    swift_report, swift_results, witness,
)


CORE = {**expected(["reliability"]), **ONBOARDING["client setup"]}
APP = {key: n for key, n in expected(SWIFT).items() if key not in CORE}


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
    search = witness(app, "SEARCH_MEMORY")
    document(search)
    try:
        from score_search_memory import grade
        graded = grade(("SEARCH_MEMORY_V1 " + search + "\n").encode())
    except ImportError:
        raise Inconclusive("search grader unavailable") from None
    return {
        "kind": "CI observations requiring independent source and job verification",
        "swift": {name: swift_report(name, results) for name in SWIFT},
        "restore_controls": controls(),
        "reliability": restore,
        "meeting": meeting_score(app),
        "search": search_score(None, graded),
    }
