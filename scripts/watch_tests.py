import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import tempfile
import time

QUIET = 180
REPORTS = 3
SHOWN = 25
RUNNERS = ("swiftpm-testing-helper", "xctest")


def say(line):
    print(f"watch_tests: {line}", file=sys.stderr, flush=True)


class Progress:
    def __init__(self, path):
        self.path = path
        self.file = None
        self.offset = 0
        self.rest = b""
        self.running = {}

    def read(self):
        try:
            now = self.path.stat()
        except FileNotFoundError:
            return False
        if now.st_ino != self.file or now.st_size < self.offset:
            self.file, self.offset, self.rest, self.running = now.st_ino, 0, b"", {}
        if now.st_size == self.offset:
            return False
        with self.path.open("rb") as stream:
            stream.seek(self.offset)
            data = stream.read()
        self.offset += len(data)
        *lines, self.rest = (self.rest + data).split(b"\n")
        for line in lines:
            self.take(line)
        return True

    def take(self, line):
        try:
            payload = json.loads(line)["payload"]
            kind, test = payload["kind"], payload.get("testID")
        except (ValueError, KeyError, TypeError, AttributeError):
            return
        if kind == "runStarted" or kind == "runEnded":
            self.running = {}
        elif kind == "testStarted" and test:
            self.running[test] = time.monotonic()
        elif kind in ("testEnded", "testSkipped"):
            self.running.pop(test, None)

    def unfinished(self):
        return {
            test: since for test, since in self.running.items() if re.search(r"/[^/]+\.swift:\d+:\d+$", test)
        }


def runners(parent):
    listing = subprocess.run(
        ["/bin/ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True, timeout=20
    ).stdout
    rows = [line.split(None, 2) for line in listing.splitlines()]
    family, found = {parent}, []
    for _ in range(8):
        family |= {int(pid) for pid, ppid, _ in rows if int(ppid) in family}
    for pid, _, command in rows:
        if int(pid) in family and os.path.basename(command) in RUNNERS:
            found.append(int(pid))
    return found


def stacks(pid):
    with tempfile.TemporaryDirectory() as folder:
        path = pathlib.Path(folder, "sample.txt")
        subprocess.run(
            ["/usr/bin/sample", str(pid), "1", "-mayDie", "-file", str(path)],
            capture_output=True,
            timeout=60,
        )
        text = path.read_text(errors="replace") if path.exists() else ""
    threads = []
    for block in re.split(r"\n(?=    \d+ Thread_)", text.split("Total number in stack")[0])[1:]:
        lines = block.splitlines()
        frames = [re.sub(r"^[\s+!:|]*\d+\s+", "", line).split("  [0x")[0].strip() for line in lines[1:]]
        ours = [frame for frame in frames if "Tests" in frame or "Recall" in frame]
        if ours:
            threads.append((lines[0].split(None, 1)[1].strip(), ours[-6:], frames[-1]))
    return threads


def report(progress, parent, quiet):
    say(f"no test has started or ended for {round(quiet)} seconds")
    waiting = sorted(progress.unfinished().items(), key=lambda item: item[1])
    say(f"{len(waiting)} tests have started and not ended, longest first:")
    for test, since in waiting[:SHOWN]:
        say(f"  {round(time.monotonic() - since)} s  {test}")
    if len(waiting) > SHOWN:
        say(f"  and {len(waiting) - SHOWN} more")
    for pid in runners(parent):
        threads = stacks(pid)
        say(f"test process {pid}: {len(threads)} threads are inside Recall or its tests")
        for title, ours, last in threads[:SHOWN]:
            say(f"  {title}")
            for frame in ours:
                say(f"    {frame[:220]}")
            if last != ours[-1]:
                say(f"    waiting in {last[:160]}")


def watch(command, quiet=QUIET):
    pause = min(1.0, quiet / 10)
    with tempfile.TemporaryDirectory() as folder:
        path = pathlib.Path(folder, "events.jsonl")
        progress = Progress(path)
        child = subprocess.Popen(
            [*command, "--event-stream-output-path", str(path), "--event-stream-version", "0"]
        )
        for number in (signal.SIGINT, signal.SIGTERM):
            signal.signal(number, lambda received, _: child.send_signal(received))
        moved, reported, count = time.monotonic(), False, 0
        while child.poll() is None:
            time.sleep(pause)
            if progress.read():
                moved, reported = time.monotonic(), False
            silent = time.monotonic() - moved
            if silent >= quiet and progress.running and not reported and count < REPORTS:
                reported, count = True, count + 1
                try:
                    report(progress, child.pid, silent)
                except Exception as error:
                    say(f"could not describe the stuck run ({type(error).__name__}: {error})")
        return child.returncode if child.returncode >= 0 else 128 - child.returncode


if __name__ == "__main__":
    arguments = sys.argv[1:]
    limit = QUIET
    if arguments and arguments[0].startswith("--quiet="):
        limit = float(arguments.pop(0).split("=")[1])
    if not arguments:
        sys.exit("usage: watch_tests.py [--quiet=SECONDS] swift test ...")
    sys.exit(watch(arguments, limit))
