import hashlib
import json
import os
import subprocess
import sys

RECORD = ".build/source-times.json"
INPUTS = ["Sources", "Tests", "Package.swift", "Package.resolved"]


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


def valid(times):
    return isinstance(times, dict) and all(
        isinstance(entry, list)
        and len(entry) == 2
        and isinstance(entry[0], str)
        and type(entry[1]) is int
        for entry in times.values()
    )


def restore():
    try:
        with open(RECORD) as file:
            times = json.load(file)
    except (OSError, ValueError):
        times = None
    if not valid(times):
        print("No usable file times, so everything counts as changed.")
        return
    names = tracked()
    kept = 0
    for name in names:
        known = times.get(name)
        if known and known[0] == digest(name):
            os.utime(name, ns=(known[1], known[1]))
            kept += 1
    print(f"Kept the times of {kept} unchanged files, {len(names) - kept} new or changed.")


if __name__ == "__main__":
    if sys.argv[1:] == ["save"]:
        save()
    elif sys.argv[1:] == ["restore"]:
        restore()
    else:
        sys.exit("usage: scripts/ci_times.py save|restore")
