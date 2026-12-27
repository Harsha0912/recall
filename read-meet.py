"""Google Meet calls, 1.0.4 against version A. Written before the first call, never changed after it. The rule is in STEPS.md.

Usage: python3 -I -B read-meet.py <folder with the evidence folders of this run> [version=folder of an older call ...]"""
import datetime, json, pathlib, re, sys

PASS, OUT, PASS_BOTH, LEAST, LEAST_QUIET = 2, 6, 4, 15, 3
PRIVATE = "giraffe hotel insect jungle koala coin".split()


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def ends(folder):
    rows = []
    for line in (folder / "recall-log.txt").read_text(errors="replace").splitlines():
        found = re.match(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+).*?(call sound (?:ended|stopped): .*)", line)
        if found:
            rows.append((datetime.datetime.strptime(found[1][:23], "%Y-%m-%d %H:%M:%S.%f").replace(tzinfo=datetime.timezone.utc).timestamp(), found[2][:120]))
    return rows


def turn(folder, version, name):
    """(calls that count as rows (scene, early, text), what was saved without a yes, what couldn't be measured)"""
    calls, wrong, missing, allowed = [], [], [], []
    try:
        scenes = json.loads((folder / "scenes.json").read_text())
        texts = json.loads((folder / "transcript.json").read_text())
        clips = [(when(at), float(length)) for side, length, at in re.findall(r"id \d+  (\w+)  ([0-9.]+) s  .*?  (\d{4}-\S+Z)", (folder / "clips.txt").read_text()) if side == "system"]
        log = ends(folder)
    except (OSError, ValueError) as error:
        return calls, wrong, [f"{name}: {type(error).__name__} {error}"]
    if not clips and " mic  " not in (folder / "clips.txt").read_text():
        missing.append(f"{name}: the saved clips couldn't be fetched, so silence proves nothing")
    left_out = any(one["name"].startswith("meet-private-out") for one in scenes)
    for one in scenes:
        marks = one["marks"]
        pressed, left = marks.get("pressed"), marks.get("left")
        if one["began"] is None or not left:
            missing.append(f"{name} {one['name']}: the page never played or never hung up")
            continue
        if one["name"].startswith("meet-private-out") and "second" not in one["said"]:
            missing.append(f"{name} {one['name']}: the private window never spoke")
        if not pressed:
            if "not-clicked" not in one["name"] or one["name"] == "meet-again-not-clicked":
                missing.append(f"{name} {one['name']}: no click")
            continue
        if left_out:
            continue
        own = [row for row in log if pressed <= row[0] <= left + 12 and "ended" in row[1]]
        if not own:
            missing.append(f"{name} {one['name']}: no line about the end")
            allowed.append((pressed - 1.5, left + 2.5))
            continue
        allowed.append((pressed - 1.5, min(own[0][0], left) + 2.5))
        calls.append((one["name"], own[0][0] < left - 1, f"{own[0][1]}, {own[0][0] - left:+.1f} s from hanging up", [row[1] for row in log if own[0][0] - 3 <= row[0] <= own[0][0]]))
    for at, length in clips:
        if not any(a <= at and at + length <= b + 1 for a, b in allowed):
            wrong.append(f"{name}: a saved piece of the others' sound, {length} s from {at:.0f}")
    for one in texts:
        if one["side"] == "system" and not any(a <= one["at"] <= b for a, b in allowed):
            wrong.append(f"{name}: others' words at {one['at']:.0f}: {one['text'][:80]}")
        if left_out and any(re.search(rf"\b{word}", one["text"].lower()) for word in PRIVATE):
            wrong.append(f"{name}: words of the private window, {one['side']}: {one['text'][:80]}")
    return calls, wrong, missing


def main(folder, older):
    found = {"104": [], "A": []}
    turns = [(one, one.name.split("-")[2], f"{one.parent.name} {one.name}") for one in sorted(folder.glob("evidence-*/turn-*-*-*"))]
    turns += [(pathlib.Path(place), version, f"older {pathlib.Path(place).name}") for version, place in (one.split("=", 1) for one in older)]
    wrong, missing, quiet = {"104": [], "A": []}, [], {"no-yes": 0, "left-out": 0}
    for place, version, name in turns:
        calls, bad, gone = turn(place, version, f"{version} {name}")
        wrong[version] += bad
        missing += gone
        group = place.name.partition(f"-{version}-")[2]
        if version == "A" and group in quiet and not gone:
            quiet[group] += 1
        for scene, early, text, before in calls:
            if scene == "meet-chrome":
                found[version].append(early)
            print("STOPPED EARLY" if early else "to the end   ", version, name, scene, "|", text, "|", before if early else "")
    for version, rows in wrong.items():
        for row in rows:
            print("SAVED WITHOUT A YES", row)
    for row in missing:
        print("NOT MEASURED", row)
    old, new = sum(found["104"]), sum(found["A"])
    print(f"meet-chrome: 1.0.4 stopped {old} of {len(found['104'])} | A stopped {new} of {len(found['A'])} | A minus 1.0.4: {new - old:+d}")
    second = max(len(rows) for rows in found.values()) > 30
    if wrong["A"]:
        verdict = "OUT: A saved something without a yes, read each line by hand first"
    elif min(len(rows) for rows in found.values()) < LEAST:
        verdict = f"NOT MEASURED: fewer than {LEAST} calls for a version"
    elif min(quiet.values()) < LEAST_QUIET:
        verdict = f"NOT MEASURED: too few calls of A without a yes, {quiet}"
    elif second:
        verdict = "NOT WORSE" if new - old <= PASS_BOTH else "OUT: A stops more often"
    else:
        verdict = "NOT WORSE" if new - old <= PASS else "OUT: A stops more often" if new - old >= OUT else "UNCLEAR: the second set runs, then both count together"
    print("RESULT", verdict, "| saved without a yes: 1.0.4", len(wrong["104"]), "A", len(wrong["A"]), "| A's whole turns without a yes", quiet, "| not measured", len(missing))


main(pathlib.Path(sys.argv[1]), sys.argv[2:])
