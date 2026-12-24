import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
PATCHES = ROOT / "scripts/measure-build"
BUILD = ROOT / ".build"
SAVED = ROOT.parent / "saved-builds"
SOURCES = ["checkouts", "repositories", "artifacts", "workspace-state.json"]
MANIFESTS = pathlib.Path.home() / "Library/Caches/org.swift.swiftpm/manifests"
LOGS = pathlib.Path(os.environ["RUNNER_TEMP"]) / "builds"
OBJECTS = re.compile(r"^Recall\w*\.build$")
rows = []
failures = []


def say(text):
    print(text, flush=True)


def run(*words, **more):
    return subprocess.run(words, cwd=ROOT, check=True, **more)


def patch(name, back=False):
    run("git", "apply", *(["-R"] if back else []), str(PATCHES / f"{name}.patch"))


def fresh_checkout():
    now = time.time_ns()
    os.utime(ROOT / "Package.swift", ns=(now, now))
    os.utime(ROOT / "Package.resolved", ns=(now, now))
    for top in ("Sources", "Tests"):
        for folder, _, files in os.walk(ROOT / top):
            for name in files:
                os.utime(os.path.join(folder, name), ns=(now, now))
            os.utime(folder, ns=(now, now))


def empty():
    if BUILD.exists():
        for entry in BUILD.iterdir():
            if entry.name in SOURCES:
                continue
            if entry.is_dir() and not entry.is_symlink():
                shutil.rmtree(entry)
            else:
                entry.unlink()


def keep(name):
    SAVED.mkdir(exist_ok=True)
    if (SAVED / name).exists():
        shutil.rmtree(SAVED / name)
    run("cp", "-cpR", str(BUILD), str(SAVED / name))


def bring_back(name):
    shutil.rmtree(BUILD)
    run("cp", "-cpR", str(SAVED / name), str(BUILD))


def build(label):
    fresh_checkout()
    if MANIFESTS.exists():
        shutil.rmtree(MANIFESTS)
    LOGS.mkdir(exist_ok=True)
    say(f"::group::{label}")
    start = time.monotonic()
    ready = None
    modules = set()
    log = LOGS / (re.sub(r"\W+", "-", label) + ".log")
    with open(log, "w") as file:
        process = subprocess.Popen(
            ["scripts/ci.sh", "build"],
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        for line in process.stdout:
            passed = time.monotonic() - start
            file.write(f"{passed:7.1f} {line}")
            if ready is None and "Building for debugging" in line:
                ready = passed
            step = re.search(r"\] (Compiling|Emitting module|Linking|Copying) (\S+)(?: (\S+))?", line)
            if step:
                say(f"{passed:7.1f} {step[0]}")
                if step[1] in ("Compiling", "Emitting module"):
                    modules.add(step[2])
            elif re.search(r"error:|Kept |Built again|Build complete|No usable", line):
                say(f"{passed:7.1f} {line.rstrip()}")
        code = process.wait()
    total = time.monotonic() - start
    say("::endgroup::")
    swap = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout.strip()
    rows.append((label, total, ready or 0, len(modules)))
    say(f"MEASURED {label}: {total:.0f} s, {ready or 0:.0f} s of it before compiling, {len(modules)} modules touched, swap {swap}")
    if code:
        failures.append(f"{label} ended with {code}")
        summary()
        sys.exit(1)


def test_names(label):
    listed = run(
        "swift", "test", "list", "--skip-build", capture_output=True, text=True, errors="replace"
    ).stdout
    names = sorted(line for line in listed.splitlines() if re.match(r"^Recall\w+Tests\.", line))
    say(f"LISTED {label}: {len(names)} tests, {hashlib.sha256(chr(10).join(names).encode()).hexdigest()[:16]}")
    if not names:
        failures.append(f"{label} listed no tests")
    return names


def objects():
    found = {}
    for folder in (BUILD / "debug").iterdir():
        if OBJECTS.match(folder.name):
            for file in folder.rglob("*.o"):
                found[str(file.relative_to(BUILD / "debug"))] = hashlib.sha256(
                    file.read_bytes()
                ).hexdigest()
    return found


def compare(label, clean, now):
    missing = sorted(clean.keys() ^ now.keys())
    different = sorted(name for name in clean.keys() & now.keys() if clean[name] != now[name])
    say(f"COMPARED {label}: {len(clean)} files, {len(different)} different, {len(missing)} only on one side")
    for name in (missing + different)[:40]:
        say(f"  {name}")


def tests(*parts):
    for part in parts:
        start = time.monotonic()
        code = subprocess.run(["scripts/ci.sh", part], cwd=ROOT).returncode
        say(f"TESTED {part}: {time.monotonic() - start:.0f} s, exit {code}")
        if code:
            failures.append(f"tests {part} ended with {code}")


def today():
    empty()
    build("today, from nothing")
    keep("built")
    names = test_names("today")
    bring_back("built")
    patch("change-low", back=True)
    build("today, after a low change")
    patch("change-low")
    return names


def variant(name, *parts):
    patch(name)
    empty()
    build(f"{name}, from nothing")
    clean = objects()
    keep("built")
    names = test_names(name)
    tests(*parts)
    bring_back("built")
    patch("change-low", back=True)
    build(f"{name}, after a low change")
    patch("change-low")
    build(f"{name}, after the same change back")
    compare(f"{name}, after two changes against from nothing", clean, objects())
    patch("change-tests", back=True)
    build(f"{name}, after a change to tests only")
    patch("change-tests")
    patch(name, back=True)
    return names


def same(first, second):
    if first != second:
        failures.append("the two builds list different tests")
        for name in sorted(set(first) ^ set(second))[:40]:
            say(f"  only in one build: {name}")


def steady():
    empty()
    build("today, from nothing")
    clean = objects()
    keep("today")
    names = test_names("today")
    bring_back("today")
    patch("steady")
    build("steady, first build on a folder saved today")
    keep("steady")
    same(names, test_names("steady"))
    patch("steady", back=True)
    for change in (None, "change-tests", "change-low"):
        what = {
            None: "nothing changed",
            "change-tests": "after a change to tests only",
            "change-low": "after a low change",
        }[change]
        for name in ("today", "steady"):
            bring_back(name)
            if name == "steady":
                patch("steady")
            if change:
                patch(change, back=True)
            build(f"{name}, {what}")
            if change:
                patch(change)
            if change == "change-low":
                build(f"{name}, after the same change back")
                compare(f"{name}, after two changes against from nothing", clean, objects())
            if name == "steady":
                patch("steady", back=True)


def summary():
    lines = ["| Build | Seconds | Before compiling | Compiling and linking | Modules |", "|---|---|---|---|---|"]
    for label, total, ready, modules in rows:
        lines.append(f"| {label} | {total:.0f} | {ready:.0f} | {total - ready:.0f} | {modules} |")
    lines += [f"- Failed: {failure}" for failure in failures]
    say("\n".join(lines))
    if "GITHUB_STEP_SUMMARY" in os.environ:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as file:
            file.write("\n".join(lines) + "\n")


def main():
    if os.environ.get("GITHUB_ACTIONS") != "true":
        sys.exit("This empties build folders and caches, so it only runs on GitHub.")
    plan = sys.argv[1]
    run("swift", "package", "resolve")
    if plan == "whole":
        first = today()
        same(first, variant("whole", "main", "legacy", "mcp"))
    elif plan == "whole-first":
        first = variant("whole", "app", "serial")
        same(first, today())
    elif plan == "tests":
        first = today()
        same(first, variant("tests"))
    elif plan == "steady":
        steady()
    else:
        sys.exit(f"unknown plan: {plan}")
    summary()
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
