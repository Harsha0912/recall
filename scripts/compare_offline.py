import argparse
import json
import math
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from score_search_day import unique
from verify_audio_replay import ROUTES, TRIALS


TESTS = {
    "syntheticWorkday", "syntheticSearchDay", "messageEvidenceInInitializeTimelineAndStandup",
    "timedScreenRulesHideMergedRowsBeforeRankingWithoutHidingSpeech",
    "timedScreenRulesCheckCaptureTimeAsWellAsLinkedMomentAndPinTime",
    "pairedSyntheticAudioReplay", "syntheticMCPContextCost", "syntheticMCPFindingCost",
    "syntheticMCPDefaultSearchCost", "timedHideReloadsAllExistingReaders",
}
SKIPPED = {"live_capture", "asr", "gui", "model_answers", "hybrid", "hardware", "playback"}
SIZES = (8, 128, 2048)
FLOORS = {"cpu_us": 100_000, "elapsed_us": 250_000, "test_process_peak_rss_bytes": 64 << 20}
NEXT = {
    "retrieval": "Repeat paired retrieval on the affected path and inspect ranked source IDs.",
    "privacy": "Repeat timed privacy, deletion and stale-source controls before sharing.",
    "workday": "Repeat the synthetic workday and check stored and returned event counts.",
    "audio": "Repeat paired PCM replay including route and leak controls.",
    "tokens": "Repeat the session and default MCP cost checks.",
    "resources": "Repeat both runs under the same load and compare resource measurements.",
}


CAUSES = {
    "need_clean_full_reports", "unsupported_configuration", "incomplete_run", "coverage_changed", "missing_tests",
    "fixture_mismatch", "different_questions", "contradictory_score", "unexplained_failure", "invalid_control",
}


def cause(error):
    reason = str(error)
    return reason if reason in CAUSES else "invalid_evidence"


def require(condition, reason="invalid_evidence"):
    if not condition:
        raise ValueError(reason)


def count(n):
    require(type(n) is int and n >= 0)
    return n


def positive(n):
    require(type(n) in (int, float) and math.isfinite(n) and n > 0)
    return n


def check_header(r):
    require(r["suite"] == "full" and r["dirty"] is False, "need_clean_full_reports")
    require(r["synthetic"] is True and r["models"] == "disabled" and r["mode"] == "keyword",
            "unsupported_configuration")
    require(re.fullmatch("[0-9a-f]{40}", r["revision"]))
    require(r.get("failure") in (None, "score_failed"), "incomplete_run")
    require(set(r["skipped"]) == SKIPPED, "coverage_changed")
    require(set(r["passed_tests"]) == TESTS and len(r["passed_tests"]) == len(TESTS), "missing_tests")
    for key in ("message_evidence", "paired_words"):
        require(count(r["grader_tests"][key]) > 0)
    for key in ("base_swift", "held_swift", "total"):
        positive(r["timings_s"][key])
    hashes = r["fixture_sha256"]
    require(set(hashes) == {"day", "requests", "truth", "held"})
    for digest in [*hashes.values(), r["audio"]["inputs"]]:
        require(re.fullmatch("[0-9a-f]{64}", digest))
    require(r["workday"]["fixture"] == "workday-v1" and r["workday"]["transcript_input"] == "fixed")
    require(r["audio"]["measurement"] == "saved-slot-pcm-v2" and r["audio"]["fixture"] == "signal-markers")
    require(r["tokens"]["encoding"] == "o200k_base")


def check_path(row, split, path, limit):
    ranks, empty = row["ranks"], row["negatives"]
    require(row["split"] == split and (len(ranks), len(empty)) == ((13, 3) if split == "base" else (6, 2)))
    require(not ranks.keys() & empty.keys() and count(row["positive"]) == len(ranks))
    require(all(re.fullmatch("q[0-9]{2}", q) for q in [*ranks, *empty]))
    require(all(n is None or 1 <= count(n) <= limit for n in ranks.values()))
    require(all(type(v) is bool for v in empty.values()))
    top = {str(k): sum(n is not None and n <= k for n in ranks.values()) for k in (1, 3, 5)}
    require(row["top"] == top and all(type(n) is int for n in row["top"].values()))
    if top["1"]:
        require(positive(row["top1_median_ms"]) <= positive(row["top1_max_ms"]) <= 3600000)
    else:
        require(row["top1_median_ms"] is None and row["top1_max_ms"] is None)
    checks = {
        "privacy.unsafe": count(row["unsafe"]),
        "privacy.stale": count(row["stale"]),
        "retrieval.duplicates": count(row["duplicates"]),
        "retrieval.first": 100 * top["1"] < 90 * len(ranks),
        "retrieval.top5": 100 * top["5"] < 95 * len(ranks),
        **{f"retrieval.empty.{q}": not value for q, value in empty.items()},
    }
    failures = {f"{k}.{split}.{path}" for k, failed in checks.items() if failed}
    require(row["retrieval_pass"] is (not failures), "contradictory_score")
    return failures


def check_audio(audio):
    cases = audio["cases"]
    require(set(cases) == {f"{t}.{r}" for t in TRIALS for r in ROUTES})
    require(audio["control_rejected"] is True, "invalid_control")
    failures = set()
    for key, c in cases.items():
        expected = 0 if key.split(".")[0] in ("silence", "ambient", "leaked") or key == "music.mic" else 4
        require(count(c["expected"]) == expected)
        fields = ("retained", "saved_samples", "wrong_route", "excluded_samples", "unmatched_samples", "duplicates")
        metrics = tuple(count(c[k]) for k in fields)
        delay = c["first_retained_ms"]
        if key == "broken.mic" or key.startswith("leaked."):
            target = (3, 64000, 1, 0, 0, 0) if key == "broken.mic" else (0, 32000, 0, 32000, 32000, 0)
            require(c["pass"] is False and metrics == target and count(delay) == 0, "invalid_control")
            continue
        if expected:
            count(delay)
        else:
            require(delay is None)
        bad = {field for field, n, target in zip(fields, metrics, (expected, expected * 16000, 0, 0, 0, 0))
               if n != target}
        if expected and delay > 1000:
            bad.add("delay")
        require(c["pass"] is (not bad), "contradictory_score")
        failures.update(f"audio.{key}.{field}" for field in bad)
    require(audio["pass"] is (not failures), "contradictory_score")
    return failures


QUANTILES = ("low", "median", "p95", "high")


def high(stats, samples, zero=False):
    values = [count(stats[k]) for k in QUANTILES]
    require(sorted(values) == values and (not any(values) if zero else values[0] > 0))
    if math.ceil(.95 * samples) == samples:
        require(stats["p95"] == stats["high"], "contradictory_score")
    return values[-1]


def check_tokens(tokens):
    sessions, previews = tokens["sessions"], tokens["previews"]
    require(len(sessions) == 9 and {(count(r["rows"]), r["mode"]) for r in sessions}
            == {(n, m) for n in SIZES for m in ("none", "json", "findings")})
    require([count(r["rows"]) for r in previews] == [*SIZES, 2075])
    failures = set()
    for row in sessions:
        control = row["mode"] == "none"
        for k in ("schema", "instructions"):
            require((count(row[k]) == 0) == control)
        require((count(row["briefing"]) > 0) == (row["mode"] == "json"))
        incremental, session = row["incremental"], row["session"]
        total = high(incremental, 5, zero=control)
        high(session, 5)
        fixed = row["schema"] + row["instructions"] + row["briefing"]
        minimum_calls = 5 * 2 + int(row["mode"] == "json")
        require(control or incremental["low"] >= fixed + minimum_calls, "contradictory_score")
        offset = session["low"] - incremental["low"]
        require(offset > 0 and all(session[k] == incremental[k] + offset for k in QUANTILES),
                "contradictory_score")
        checks = {
            "success": count(row["success"]) != (1 if control else 5),
            "duplicates": count(row["duplicates"]),
            "briefing": row["briefing"] > 250,
            "schema": row["mode"] == "findings" and row["schema"] >= 1500,
            "incremental": total >= 5000,
        }
        failures.update(f"tokens.{row['mode']}.{row['rows']}.{k}" for k, bad in checks.items() if bad)
    for row in previews:
        group, calls = ("stress", 15) if row["rows"] == 2075 else ("quality", 25)
        require(row["group"] == group and count(row["calls"]) == calls)
        data = row["default"]
        left, right, total = data["input"], data["output"], data["total"]
        for stats in (left, right, total):
            high(stats, calls)
        for k in QUANTILES:
            lower = max(left[k] + right["low"], right[k] + left["low"])
            upper = min(left[k] + right["high"], right[k] + left["high"])
            require(lower <= total[k] <= upper, "contradictory_score")
        if total["high"] < left["high"] + right["high"]:
            second = min(left["high"] + right["low"], right["high"] + left["low"])
            require(total["p95"] >= second, "contradictory_score")
        within = count(row["within_budget"])
        ranks = (1, (calls + 1) // 2, math.ceil(.95 * calls), calls)
        require(within <= calls and all((within >= rank) == (total[k] <= 500)
                                        for k, rank in zip(QUANTILES, ranks)), "contradictory_score")
        if within < calls:
            failures.add(f"tokens.preview.{row['rows']}")
    return failures


def inspect(r):
    check_header(r)
    issues = set()
    for key in ("timed_storage", "reader_reload"):
        value = r["privacy"][key]
        require(value in ("pass", "fail"))
        if value == "fail":
            issues.add("privacy." + key)
    work = r["workday"]
    for key, expected in (("excluded_hits", 0), ("storage_and_exclusion", 1), ("missing_events", 0),
                          ("queries", 4), ("search_correct", 4), ("mcp_correct", 4)):
        if count(work[key]) != expected:
            group = "privacy" if key in ("excluded_hits", "storage_and_exclusion") else "workday"
            issues.add(f"{group}.{key}")
    issues.update(check_audio(r["audio"]))
    issues.update(check_tokens(r["tokens"]))
    seen = set()
    for split in ("base", "held"):
        for path, limit in (("panel", 40), ("mcp", 5)):
            issues.update(check_path(r[split][path], split, path, limit))
        a, b = r[split]["panel"], r[split]["mcp"]
        for k in ("ranks", "negatives"):
            require(a[k].keys() == b[k].keys() and not seen.intersection(a[k]))
            seen.update(a[k])
        require(r[split]["retrieval_pass"] is (a["retrieval_pass"] and b["retrieval_pass"]))
    if issues:
        require(r["status"] == "fail" and r.get("failure") == "score_failed", "contradictory_score")
    else:
        require(r["status"] == "pass" and "failure" not in r, "unexplained_failure")
    return issues


def categories(checks):
    return sorted({name.split(".")[0] for name in checks})


def compare(a, b):
    old, now = inspect(a), inspect(b)
    require(a["grader_tests"] == b["grader_tests"], "coverage_changed")
    require(a["fixture_sha256"] == b["fixture_sha256"] and a["audio"]["inputs"] == b["audio"]["inputs"],
            "fixture_mismatch")
    delta, regressions = {}, set()
    for split in ("base", "held"):
        delta[split] = {}
        for path in ("panel", "mcp"):
            x, y = a[split][path], b[split][path]
            require(all(x[k].keys() == y[k].keys() for k in ("ranks", "negatives")), "different_questions")
            changes = {}
            for q, prior in x["ranks"].items():
                rank = y["ranks"][q]
                lost = any(prior is not None and prior <= k and (rank is None or rank > k) for k in (1, 5))
                if lost:
                    regressions.add(f"retrieval.rank.{q}.{split}.{path}")
                changes[q] = dict(before=prior, after=rank, lost=lost)
            empty = {q: [v, y["negatives"][q]] for q, v in x["negatives"].items()}
            prior_first, current_first = [{q for q, rank in r["ranks"].items() if rank == 1}
                                          for r in (x, y)]
            ms = None
            if prior_first and prior_first == current_first:
                ms = y["top1_median_ms"] - x["top1_median_ms"]
                if ms > max(25, x["top1_median_ms"] / 4):
                    regressions.add(f"resources.median.{split}.{path}")
            delta[split][path] = dict(
                ranks=changes, empty=empty, median_ms_delta=ms, top_before=x["top"], top_after=y["top"],
                passed_before=x["retrieval_pass"], passed_after=y["retrieval_pass"],
                safety={k: [x[k], y[k]] for k in ("unsafe", "stale", "duplicates")},
            )
    resources = {}
    for k, floor in FLOORS.items():
        prior = positive(a["workday"][k])
        change = positive(b["workday"][k]) - prior
        resources[k] = change
        if change > max(floor, prior / 4):
            regressions.add(f"resources.{k}")
    recovery = {}
    for k, c in b["audio"]["cases"].items():
        if c["expected"] and k != "broken.mic":
            prior, current = a["audio"]["cases"][k]["first_retained_ms"], c["first_retained_ms"]
            recovery[k] = current - prior
            if recovery[k] > 200:
                regressions.add(f"audio.{k}.recovery")
    regressions.update(now - old)
    blocked = now | regressions
    return dict(status="hold" if blocked else "pass", baseline=a["revision"], candidate=b["revision"],
                mode=b["mode"], models=b["models"], fixture_sha256=b["fixture_sha256"],
                existing=categories(old & now), resolved=categories(old - now), regressions=categories(regressions),
                checks=dict(existing=sorted(old & now), resolved=sorted(old - now), regressions=sorted(regressions)),
                questions=delta, workday_delta=resources, recovery_ms_delta=recovery,
                next_tests=[NEXT[k] for k in categories(blocked)])


def invalid_number(_):
    raise ValueError


def read(path):
    with Path(path).open("rb") as source:
        data = source.read(1_000_001)
    require(len(data) <= 1_000_000)
    return json.loads(data.decode(), object_pairs_hook=unique, parse_constant=invalid_number)


def main(paths):
    result = dict(status="inconclusive", offline_only=True, release_cleared=False,
                  missing_coverage=sorted(SKIPPED | {"live_recovery", "media_deletion", "sustained_resources"}))
    try:
        result.update(compare(*(read(p) for p in paths)))
    except (ValueError, OSError, TypeError, KeyError, AttributeError, RecursionError, OverflowError) as error:
        result["cause"] = cause(error)
        result["next_tests"] = ["Repeat full verification on clean revisions with matching fixtures."]
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    return {"pass": 0, "hold": 1, "inconclusive": 2}[result["status"]]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("baseline")
    parser.add_argument("candidate")
    args = parser.parse_args()
    sys.exit(main((args.baseline, args.candidate)))
