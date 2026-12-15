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
    for name in ("review", *EVIDENCE):
        path = folder / (name + ".json")
        try:
            data[name], hashes[name] = read(path)
        except INVALID:
            failures.append(name + ".missing_or_invalid")
    result["sha256"] = hashes
    if not pin or pin != hashes.get("review"):
        failures.append("review.unpinned")
        try:
            pair = offline.compare(data["baseline"], data["candidate"])
            offline.require(pair["baseline"] != pair["candidate"])
            result["diagnostic"] = dict(
                authoritative=False, comparison=pair["status"],
                existing_retrieval_failures=sum(
                    key.startswith("retrieval.") for key in pair["checks"]["existing"]
                ),
                retrieval={
                    split: {
                        client: {role: dict(first=row[label]["1"], top5=row[label]["5"],
                                            total=len(row["ranks"]))
                                 for role, label in zip(ROLES, ("top_before", "top_after"))}
                        for client, row in clients.items()
                    } for split, clients in pair["questions"].items()
                },
            )
        except INVALID:
            pass
        return result
    review = data["review"]
    try:
        review_metadata(review)
    except INVALID:
        failures.append("review.invalid")
        return result
    result.update(pair=review["pair"], changes=review["changes"], expires=review["expires"],
                  since=review["since"], measured={k: v["measured"] for k, v in review["reports"].items()})
    if not review["since"] <= now < review["expires"]:
        failures.append("review.outside_window")
    for name, item in review["reports"].items():
        if not review["since"] <= item["measured"] <= now:
            failures.append(name + ".outside_window")
        if name in data and item["sha256"] != hashes[name]:
            failures.append(name + ".digest_mismatch")
            del data[name]
    if all(role in data for role in ROLES):
        try:
            comparison = offline.compare(data["baseline"], data["candidate"])
            for role in ROLES:
                if comparison[role] != review["pair"][role]["revision"]:
                    failures.append(role + ".revision_mismatch")
            result["offline"] = {key: comparison[key] for key in
                                 ("status", "existing", "regressions", "resolved", "workday_delta",
                                  "recovery_ms_delta", "next_tests")}
            result["offline"]["retrieval"] = {
                split: {client: {k: row[k] for k in ("top_before", "top_after", "safety")}
                        for client, row in clients.items()}
                for split, clients in comparison["questions"].items()
            }
            if comparison["status"] != "pass":
                failures.append("offline.hold")
        except INVALID:
            failures.append("offline.inconclusive")
    if "trial" in data:
        trial = data["trial"]
        try:
            fields(trial, ("pair", "path", "measured", "checks"))
            offline.require(offline.count(trial["measured"]) == review["reports"]["trial"]["measured"])
            if trial["pair"] != review["pair"]:
                failures.append("trial.identity_mismatch")
            if trial["path"] != "upgrade":
                failures.append("trial.upgrade_unproven")
            checks = trial["checks"]
            offline.require(isinstance(checks, dict) and checks.keys() <= set(CHECKS))
            for key in CHECKS:
                if checks.get(key) != "pass":
                    failures.append("trial." + key + (".missing" if key not in checks else ".not_passed"))
            result["trial"] = dict(upgrade_path=trial["path"] == "upgrade",
                                   passed=[k for k in CHECKS if checks.get(k) == "pass"])
        except INVALID:
            failures.append("trial.invalid")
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
