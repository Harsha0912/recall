import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare_offline as offline


ROLES = ("baseline", "candidate")
EVIDENCE = (*ROLES, "trial")
AREAS = {"capture", "audio", "storage", "privacy", "search", "mcp", "ui", "update", "other"}
CHECKS = (
    "baseline_signature", "candidate_signature", "call_deferral", "upgrade", "history",
    "benchmark_segments", "new_screen", "new_mic", "new_system", "search", "mcp",
    "exclusions", "deletion", "resources", "rollback_compatible", "rollback_restored",
)
INVALID = (ValueError, OSError, TypeError, KeyError, AttributeError, RecursionError, OverflowError)


def fields(obj, keys):
    offline.require(isinstance(obj, dict) and obj.keys() == set(keys))


def finite(text):
    value = float(text)
    offline.require(math.isfinite(value))
    return value


def read(path):
    offline.require(path.is_file() and not path.is_symlink())
    with path.open("rb") as stream:
        raw = stream.read(1_000_001)
    offline.require(len(raw) <= 1_000_000)
    data = json.loads(raw.decode(), parse_float=finite, object_pairs_hook=offline.unique, parse_constant=offline.invalid_number)
    offline.require(isinstance(data, dict))
    return data, hashlib.sha256(raw).hexdigest()


def review_metadata(review):
    fields(review, ("pair", "changes", "since", "expires", "reports"))
    fields(review["pair"], ROLES)
    fields(review["reports"], EVIDENCE)
    for role in ROLES:
        item = review["pair"][role]
        fields(item, ("revision", "artifact_sha256", "cdhash"))
        for key, n in (("revision", 40), ("artifact_sha256", 64), ("cdhash", 40)):
            offline.require(re.fullmatch(r"[0-9a-f]{%d}" % n, item[key]))
    a, b = (review["pair"][role] for role in ROLES)
    offline.require(all(a[k] != b[k] for k in a))
    areas = review["changes"]
    offline.require(isinstance(areas, list) and 0 < len(areas) == len(set(areas)) and set(areas) <= AREAS)
    offline.require(0 < offline.count(review["since"]) < offline.count(review["expires"]))
    for item in review["reports"].values():
        fields(item, ("sha256", "measured"))
        offline.require(re.fullmatch("[0-9a-f]{64}", item["sha256"]))
        offline.count(item["measured"])


REPORT = "Run python3 -IB scripts/verify_offline.py full on a clean checkout of the {} revision."
CAUSE_STEPS = {
    "need_clean_full_reports": "Replace {} with a full run from a clean checkout.",
    "unsupported_configuration": "Replace {} with a run using synthetic fixtures, disabled models and keyword mode.",
    "incomplete_run": "Replace {} with a run that finished.",
    "coverage_changed": "Replace {} with a run that skips only the standard areas.",
    "missing_tests": "Replace {} with a run where every required test ran.",
    "contradictory_score": "Use the unedited original {}. Its scores contradict its status.",
    "unexplained_failure": "Use the unedited original {}. It fails without a scored reason.",
    "invalid_control": "Replace {} with a run whose audio controls behave as fixed.",
    "invalid_evidence": "Replace {} with an unedited offline report.",
}
STEPS = {
    "invalid_workspace": "Pass a lowercase Plane workspace slug or omit --plane-workspace.",
    "offline.same_revision": "Both reports name one revision. Regenerate the one measured on the wrong revision.",
    "trial.missing_or_invalid": "Save the upgrade trial attestation as trial.json, one JSON object under 1 MB.",
    "trial.invalid": "Record trial.json with exactly pair, path, measured and checks "
                     "named in release_readiness.CHECKS.",
    "trial.upgrade_unproven": "Repeat the trial through the actual upgrade. "
                              "A verification_only trial cannot be relabeled.",
    "review.missing_or_invalid": "Send the three evidence files and their sha256 to the independent reviewer. "
                                 "Save the returned review.json unchanged.",
    "review.invalid": "Ask the reviewer to reissue review.json with exactly pair, changes, since, expires and reports.",
    "review.outside_window": "Ask the reviewer for a fresh review whose window includes now.",
    "trial.identity_mismatch": "Repeat the trial on the reviewed pair, or ask the reviewer to correct the pair.",
    "trial.measured_mismatch": "trial.json and the review disagree on when the trial ran. Confirm the actual time, "
                               "correct whichever is wrong and get a fresh review.",
    "offline.coverage_changed": "Regenerate one report so both ran the same grader tests.",
    "offline.fixture_mismatch": "Regenerate one report so both used identical fixtures and audio inputs.",
    "offline.different_questions": "Regenerate one report so both answered the same question set.",
    "offline.invalid_evidence": "One report lacks fields the comparison needs. Replace it with an unedited original.",
    "review.unpinned": "Get the SHA-256 of the approved review.json from the reviewer, not from this folder, "
                       "and rerun with --review-sha256.",
    "review.pin_mismatch": "This review.json is not the approved file. Restore it, or get a fresh review "
                           "and its SHA-256 from the reviewer.",
    **{f"{role}.missing_or_invalid": REPORT.format(role) + f" Save its output unchanged as {role}.json."
       for role in ROLES},
    **{f"{role}.{cause}": text.format(role + ".json") for role in ROLES for cause, text in CAUSE_STEPS.items()},
    **{f"{role}.revision_mismatch": f"{role}.json was measured on another revision. "
       + REPORT.format("reviewed " + role) for role in ROLES},
    **{name + ".outside_window": f"Ask the reviewer to reissue with the actual {name} measured time inside "
       f"the window, or repeat the {name} run." for name in EVIDENCE},
    **{name + ".digest_mismatch": f"{name}.json is not the reviewed file. Restore it, or ask the reviewer "
       "to review the current file." for name in EVIDENCE},
}


def load(folder, name, data, hashes, failures):
    try:
        data[name], hashes[name] = read(folder / (name + ".json"))
    except INVALID:
        failures.append(name + ".missing_or_invalid")


def compare_reports(data, failures):
    valid = 0
    for role in ROLES:
        if role in data:
            try:
                offline.inspect(data[role])
                valid += 1
            except INVALID as error:
                failures.append(f"{role}.{offline.cause(error)}")
    if valid < len(ROLES):
        return None
    try:
        comparison = offline.compare(data["baseline"], data["candidate"])
    except INVALID as error:
        failures.append("offline." + offline.cause(error))
        return None
    if comparison["baseline"] == comparison["candidate"]:
        failures.append("offline.same_revision")
    if comparison["status"] != "pass":
        failures.append("offline.hold")
    return comparison


def check_trial(trial, failures):
    try:
        fields(trial, ("pair", "path", "measured", "checks"))
        offline.count(trial["measured"])
        checks = trial["checks"]
        offline.require(isinstance(checks, dict) and checks.keys() <= set(CHECKS))
    except INVALID:
        failures.append("trial.invalid")
        return False
    if trial["path"] != "upgrade":
        failures.append("trial.upgrade_unproven")
    for key in CHECKS:
        if checks.get(key) != "pass":
            failures.append("trial." + key + (".missing" if key not in checks else ".not_passed"))
    return True


def next_steps(failures, comparison):
    rerun = [code.split(".")[1] for code in failures if code.startswith("trial.") and code.split(".")[1] in CHECKS]
    steps = []
    for code in failures:
        if code == "offline.hold":
            steps += comparison["next_tests"]
        elif code.startswith("trial.") and code.split(".")[1] in CHECKS:
            steps.append("Repeat the upgrade trial until it records pass for " + ", ".join(rerun) + ".")
        else:
            steps.append(STEPS[code])
    return list(dict.fromkeys(steps))


def assess(folder, pin, now, workspace=None):
    failures = []
    result = dict(status="hold", failures=failures, upgrade_authorized=False,
                  targets=dict(preview_tokens_max=500, first_percent=90, top5_percent=95, unsafe=0, stale=0,
                               duplicates=0, excluded_samples=0, first_retained_ms_max=1000),
                  reproduction="docs/release-readiness.md", checked_at=now)
    result["issues"] = ["RECAL-" + str(i) for i in (56, 153, 154, 155, 156)]
    if workspace is not None:
        if re.fullmatch("[a-z0-9-]{1,60}", workspace):
            result["tickets"] = [f"https://app.plane.so/{workspace}/browse/{issue}"
                                 for issue in result["issues"]]
        else:
            failures.append("invalid_workspace")
    data, hashes = {}, {}
    for name in EVIDENCE:
        load(folder, name, data, hashes, failures)
    comparison = compare_reports(data, failures)
    trial_valid = "trial" in data and check_trial(data["trial"], failures)
    load(folder, "review", data, hashes, failures)
    pinned = bool(pin) and pin == hashes.get("review")
    result["sha256"] = {name: digest for name, digest in hashes.items() if pinned or name != "review"}
    review, reviewed = data.get("review"), set()
    if review is not None and pin and not pinned:
        failures.append("review.pin_mismatch")
        review = None
    if review is not None:
        try:
            review_metadata(review)
        except INVALID:
            failures.append("review.invalid")
            review = None
    if review is not None:
        if not review["since"] <= now < review["expires"]:
            failures.append("review.outside_window")
        for name, item in review["reports"].items():
            if not review["since"] <= item["measured"] <= now:
                failures.append(name + ".outside_window")
            if name in data:
                if item["sha256"] == hashes[name]:
                    reviewed.add(name)
                else:
                    failures.append(name + ".digest_mismatch")
        if comparison:
            for role in ROLES:
                if comparison[role] != review["pair"][role]["revision"]:
                    failures.append(role + ".revision_mismatch")
        if trial_valid:
            if data["trial"]["measured"] != review["reports"]["trial"]["measured"]:
                failures.append("trial.measured_mismatch")
            if data["trial"]["pair"] != review["pair"]:
                failures.append("trial.identity_mismatch")
    if not pin:
        failures.append("review.unpinned")
    trusted = pinned and review is not None
    if trusted:
        result.update(pair=review["pair"], changes=review["changes"], expires=review["expires"],
                      since=review["since"], measured={k: v["measured"] for k, v in review["reports"].items()})
    if trusted and comparison and reviewed.issuperset(ROLES):
        result["offline"] = {key: comparison[key] for key in
                             ("status", "existing", "regressions", "resolved", "workday_delta",
                              "recovery_ms_delta", "next_tests")}
        result["offline"]["retrieval"] = {
            split: {client: {k: row[k] for k in ("top_before", "top_after", "safety")}
                    for client, row in clients.items()}
            for split, clients in comparison["questions"].items()
        }
    elif comparison and comparison["baseline"] != comparison["candidate"]:
        result["diagnostic"] = dict(
            authoritative=False, comparison=comparison["status"],
            existing_retrieval_failures=sum(key.startswith("retrieval.") for key in comparison["checks"]["existing"]),
            retrieval={
                split: {
                    client: {role: dict(first=row[label]["1"], top5=row[label]["5"], total=len(row["ranks"]))
                             for role, label in zip(ROLES, ("top_before", "top_after"))}
                    for client, row in clients.items()
                } for split, clients in comparison["questions"].items()
            },
        )
    if trusted and trial_valid and "trial" in reviewed:
        checks = data["trial"]["checks"]
        result["trial"] = dict(upgrade_path=data["trial"]["path"] == "upgrade",
                               passed=[k for k in CHECKS if checks.get(k) == "pass"])
    result["next"] = next_steps(failures, comparison)
    if not failures:
        result["status"] = "ready"
    return result


def main():
    parser = argparse.ArgumentParser(description="Assess a reviewed offline evidence bundle without updating.")
    parser.add_argument("folder", type=Path)
    parser.add_argument("--review-sha256")
    parser.add_argument("--plane-workspace")
    args = parser.parse_args()
    result = assess(args.folder, args.review_sha256, int(time.time()), args.plane_workspace)
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    return int(result["status"] != "ready")


if __name__ == "__main__":
    sys.exit(main())
