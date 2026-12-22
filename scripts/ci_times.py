import hashlib
import json
import os
import subprocess
import sys

RECORD = ".build/source-times.json"
MANIFESTS = ["Package.swift", "Package.resolved"]
INPUTS = ["Sources", "Tests", *MANIFESTS]


def tracked():
    listed = subprocess.run(
        ["git", "ls-files", "-z", "--", *INPUTS], check=True, capture_output=True, text=True
    ).stdout
    return [name for name in listed.split("\0") if os.path.isfile(name) and not os.path.islink(name)]


def digest(name):
    with open(name, "rb") as file:
        return hashlib.sha256(file.read()).hexdigest()


def save():
    times = {name: [digest(name), os.stat(name).st_mtime_ns] for name in tracked()}
    with open(RECORD + ".new", "w") as file:
        json.dump(times, file)
    os.replace(RECORD + ".new", RECORD)
    print(f"Recorded the times of {len(times)} files.")


def recorded():
    try:
        with open(RECORD) as file:
            times = json.load(file)
    except (OSError, ValueError, RecursionError):
        return None
    if not isinstance(times, dict):
        return None
    for entry in times.values():
        if not isinstance(entry, list) or len(entry) != 2:
            return None
        if not isinstance(entry[0], str) or type(entry[1]) is not int:
            return None
        if not 0 <= entry[1] < 2**62:
            return None
    return times


def modules():
    environment = {key: value for key, value in os.environ.items() if key != "RECALL_TEST_PART"}
    try:
        described = subprocess.run(
            ["swift", "package", "dump-package"], capture_output=True, text=True, env=environment
        )
        targets = json.loads(described.stdout)["targets"] if described.returncode == 0 else []
        folders, needs = {}, {}
        for target in targets:
            name = target["name"]
            parent = "Tests" if target["type"] == "test" else "Sources"
            folders[(target.get("path") or f"{parent}/{name}").rstrip("/") + "/"] = name
            needs[name] = {
                (dependency.get("byName") or dependency.get("target") or [None])[0]
                for dependency in target["dependencies"]
            }
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {}, {}
    return folders, needs


def rebuilt(changed, folders, needs):
    dirty = set()
    for name in changed:
        owners = [module for folder, module in folders.items() if name.startswith(folder)]
        if len(owners) != 1:
            return None
        dirty.update(owners)
    while True:
        more = {module for module, used in needs.items() if used & dirty} - dirty
        if not more:
            return dirty
        dirty |= more


def restore():
    times = recorded()
    if times is None:
        print("No usable file times, so everything counts as changed.")
        return
    now = {name: digest(name) for name in tracked()}
    changed = {
        name for name in now.keys() | times.keys() if now.get(name) != times.get(name, [None])[0]
    }
    folders, needs = modules()
    dirty = rebuilt(changed, folders, needs) if folders else None
    if dirty is None:
        print("Kept no file times, so everything counts as changed.")
        return
    skipped = tuple(folder for folder, module in folders.items() if module in dirty)
    kept = [name for name in now if not name.startswith(skipped)] if skipped else list(now)
    for name in kept:
        os.utime(name, ns=(times[name][1], times[name][1]))
    print(f"Kept the times of {len(kept)} of {len(now)} files. {len(changed)} changed.")
    print("Built again: " + (", ".join(sorted(dirty)) or "nothing"))


if __name__ == "__main__":
    if sys.argv[1:] == ["save"]:
        save()
    elif sys.argv[1:] == ["restore"]:
        restore()
    else:
        sys.exit("usage: scripts/ci_times.py save|restore")
