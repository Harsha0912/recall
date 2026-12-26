import os
import re
import signal
import subprocess
import sys
import threading
import time

COMMIT = "701ea319b4a28c1e1ca4b80fff013c176a9de1c0"
NAME = "anOpenSearchShowsALineSavedAMomentLater"
FILTER = f"[./]{NAME}[(/]"
VIEW = "Sources/RecallApp/SearchPanelView.swift"
TEST = "Tests/RecallAppTests/SearchNewWordsTests.swift"
FILES = (VIEW, TEST)
BUILD = [
    "swift", "build", "--build-tests", "-Xswiftc", "-enable-incremental-file-hashing",
    "--disable-index-store", "-debug-info-format", "none",
]
RUN = ["swift", "test", "--skip-build", "--no-parallel", "--filter", FILTER]
WATCH = """        .task(id: model.newWordsWatch) {
            guard model.newWordsWatch != nil, let search = model.search else { return }
            await model.watchNewWords(using: search) { canAccess(search.context) }
        }
"""
WAIT = """    try await waitFor {
        host.layoutSubtreeIfNeeded()
        return stage.texts == [line]
    }
"""
WAIT_AND_SAY = """    do {
        try await waitFor {
            host.layoutSubtreeIfNeeded()
            return stage.texts == [line]
        }
    } catch {
        print("NEW LINE MISSING, rows shown: \\(stage.texts.count), search finished: \\(!model.loading)")
        Issue.record("The new line is missing in the list")
        throw error
    }
"""
DEADLINE = time.monotonic() + 23 * 60


def git(*words):
    return subprocess.run(["git", *words], check=True, capture_output=True, text=True).stdout.strip()


def run(title, command, minutes):
    limit = max(1, min(minutes * 60, DEADLINE - time.monotonic()))
    print(f"== {title}", flush=True)
    began = time.monotonic()
    late = threading.Event()
    lines = []
    process = subprocess.Popen(
        command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        start_new_session=True,
    )

    def stop():
        late.set()
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    timer = threading.Timer(limit, stop)
    timer.start()
    try:
        for raw in process.stdout:
            line = re.sub(r"\x1b\[[0-9;]*m", "", raw.decode("utf-8", "replace")).rstrip()
            lines.append(line)
            print(line, flush=True)
        code = process.wait()
    finally:
        timer.cancel()
        stop_leftovers(process.pid)
    print(f"== {title}: ended with {code} after {time.monotonic() - began:.0f} seconds", flush=True)
    if late.is_set():
        print(f"== {title}: stopped by the time limit", flush=True)
    return code, lines, late.is_set()


def stop_leftovers(group):
    try:
        os.killpg(group, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def replace_once(path, old, new):
    with open(path, encoding="utf-8") as file:
        text = file.read()
    if text.count(old) != 1:
        raise RuntimeError(f"{path} doesn't have the expected lines exactly once.")
    with open(path, "w", encoding="utf-8") as file:
        file.write(text.replace(old, new))


def with_the_change():
    code, lines, late = run("The test with the change", RUN, 6)
    passed = [
        line for line in lines if re.match(rf"\S+ Test {NAME}\(before:\) with 2 test cases passed after ", line)
    ]
    total = [line for line in lines if re.match(r"\S+ Test run with 1 test in \d+ suites? passed after ", line)]
    return code == 0 and not late and len(passed) == 1 and len(total) == 1


def without_the_change():
    code, lines, late = run("The test without the change", RUN, 9)
    missing = [
        found[1]
        for found in (re.search(r"NEW LINE MISSING, rows shown: (\d+), search finished: true$", line) for line in lines)
        if found
    ]
    failed = [
        line for line in lines if re.match(rf"\S+ Test {NAME}\(before:\) with 2 test cases failed after ", line)
    ]
    total = [line for line in lines if re.match(r"\S+ Test run with 1 test in \d+ suites? failed after ", line)]
    limits = [line for line in lines if "Time limit was exceeded" in line]
    crashed = [line for line in lines if re.search(r"Fatal error|unexpected signal", line)]
    return (
        code == 1 and not late and not crashed and len(failed) == 1 and len(total) == 1 and len(limits) >= 2
        and len(missing) == 2 and missing.count("0") == 1
    )


def proof():
    ran, failed = 0, 0
    if git("rev-parse", "HEAD") != COMMIT or git("status", "--porcelain"):
        print("This isn't a clean checkout of the expected commit.")
        return ran, 1
    originals = {}
    for path in FILES:
        with open(path, "rb") as file:
            originals[path] = file.read()
    try:
        ran += 1
        if not with_the_change():
            print("WRONG: the test didn't pass with the change.", flush=True)
            return ran, failed + 1
        print("RIGHT: the test passes with the change.", flush=True)
        replace_once(VIEW, WATCH, "")
        replace_once(TEST, WAIT, WAIT_AND_SAY)
        code, _, late = run("Build without the change", BUILD, 12)
        if code != 0 or late:
            print("WRONG: the build without the change broke, so nothing is proven.", flush=True)
            return ran, failed + 1
        ran += 1
        if not without_the_change():
            print("WRONG: the test didn't fail in the expected way without the change.", flush=True)
            return ran, failed + 1
        print("RIGHT: without the change, the new line is missing in both cases.", flush=True)
        return ran, failed
    finally:
        for path, data in originals.items():
            with open(path, "wb") as file:
                file.write(data)


if __name__ == "__main__":
    ran, failed = 0, 1
    try:
        ran, failed = proof()
        if git("status", "--porcelain"):
            print("WRONG: the files aren't back as they were.")
            failed += 1
    except Exception as error:
        print(f"WRONG: {type(error).__name__}: {error}")
        failed = max(failed, 1)
    if ran != 2 and not failed:
        failed = 1
    print(f"CHECKS: {ran} ran, {failed} failed", flush=True)
    sys.exit(0 if ran == 2 and failed == 0 else 1)
