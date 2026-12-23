#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -I - "$@" <<'PY'
import collections
import os
import re
import subprocess
import sys

KNOWN = "scripts/test-waits-known.txt"
SHARED = "Tests/RecallProcessTestSupport/Waiting.swift"
SHORTEST = 60
UNITS = {
    "nanoseconds": 1e-9,
    "microseconds": 1e-6,
    "milliseconds": 0.001,
    "seconds": 1,
    "minutes": 60,
    "": 1,
}
SLEEP = re.compile(
    r"\b(?:Task|Thread|Darwin|Foundation)\.(?:u|nano)?sleep\(|ContinuousClock\(\)\.sleep\("
    r"|(?<![.\w])(?:u|nano)?sleep\(|RunLoop\.\w+\.run\((?:until|mode)"
)
PAUSE = re.compile(SLEEP.pattern + r"|\bTask\.yield\(")
CHECK = re.compile(r"#(?:expect|require)\(")
TEXT = re.compile(r'"(?:[^"\\]|\\.)*"')
SPAN = (
    r"(?:Duration|DispatchTimeInterval)?"
    r"(?:\.(nanoseconds|microseconds|milliseconds|seconds|minutes)\(\s*)?(\d[\d_]*(?:\.\d+)?)\b"
)
NOW = r"(?:(?:DispatchTime|DispatchWallTime|ContinuousClock)?\.now(?:\(\))?\s*\+\s*)"
LIMITS = [
    re.compile(
        r"\b(?:within|atMost|timeout|wallTimeout|timeLimit|timeoutInterval)\b(?:\s+\w+)?\s*[(:=]\s*"
        r"(?:[\w.]+\s*=\s*)?" + NOW + "?" + SPAN
    ),
    re.compile(r"\b(?:wait\w*\(for|upTo):\s*(?=\D)" + SPAN),
    re.compile(r"\b(?:deadline|end|limit|until)\b[^=]*=\s*[\w.()]*" + NOW + SPAN),
    re.compile(r"\b(?:deadline|end|limit|until)\b[^=]*=.*\bDate(?:\(\)|\.now)\s*\+\s*()(\d[\d_]*(?:\.\d+)?)\b"),
    re.compile(r"\bDate\(timeIntervalSinceNow:\s*()(\d[\d_]*(?:\.\d+)?)\s*\)"),
    re.compile(r"\.now\.advanced\(by:\s*" + SPAN),
    re.compile(r"\.duration\(to:[^()]*\)\s*<=?\s*" + SPAN),
    re.compile(r"\bmeasure\b.*\}\s*<=?\s*" + SPAN),
    re.compile(r"\b(?:deadline|end|limit|until)\b[^=]*=.*\bDate(?:\(\)|\.now)\.addingTimeInterval\(\s*()(\d[\d_]*(?:\.\d+)?)\s*\)"),
    re.compile(r"\bDate(?:\(\)|\.now)\.timeIntervalSince\([^()]*\)\s*<=?\s*()(\d[\d_]*(?:\.\d+)?)\b"),
    re.compile(r"\.now\s*-\s*\w+\s*<=?\s*" + SPAN),
]
FUNC = re.compile(r"\bfunc\s+\w+")
CONDITION = re.compile(r"\)\s*(?:async\s*)?(?:throws\s*)?->\s*Bool\b")
LOOP = re.compile(r"\b(?:while|for|repeat)\b")
POLL = re.compile(r"\bwhile\b|\bfor\s+_\s+in\b.*\bwhere\b|\brepeat\s*\{")
TRIES = re.compile(r"\bfor\s+_\s+in\b")
LEAVES = re.compile(r"\bif\b.*\b(?:break|return)\b")
SAY = {
    "sleep-then-check": "sleeps and then checks. Wait for the event: "
    "try await waitUntil(\"what\") { ... }. For something that must not happen: staysFalse",
    "short-limit": "gives up in under 60 seconds. Use waitUntil, which has no limit to choose",
    "own-wait": "is another private wait. Use waitUntil from RecallProcessTestSupport",
}


def body_of(lines, start):
    depth = 0
    opened = False
    head = []
    body = []
    for line in lines[start:]:
        (body if opened else head).append(line)
        depth += line.count("{") - line.count("}")
        if not opened and line.rstrip().endswith("{"):
            opened = True
        if opened and depth <= 0:
            break
        if not opened and len(head) > 12:
            break
    return " ".join(head), body, len(head)


def whole_call(lines, index):
    text = lines[index]
    start = SLEEP.search(text).start()
    last = index
    while text[start:].count("(") > text[start:].count(")") and last + 1 < len(lines):
        last += 1
        text += " " + lines[last].strip()
        if last - index > 6:
            break
    return text, last


def limits_in(line):
    for pattern in LIMITS:
        for unit, number in pattern.findall(line):
            yield float(number.replace("_", "")) * UNITS[unit]


def polls(lines, index):
    tries = TRIES.search(lines[index])
    if not (tries or POLL.search(lines[index])) or "Task.isCancelled" in lines[index]:
        return False
    head, body, _ = body_of(lines, index)
    inside = [head, *body]
    if tries and " where " not in head and not any(LEAVES.search(line) for line in inside):
        return False
    return len(body) <= 6 and any(PAUSE.search(line) for line in inside)


def found(text):
    said_in = text.split("\n")
    lines = [TEXT.sub('""', line) for line in said_in]
    result = []
    helper_until = -1
    for index, line in enumerate(lines):
        said = " ".join(said_in[index].split())
        if SLEEP.search(line):
            call, last = whole_call(lines, index)
            after = last + 1
            while after < len(lines) and lines[after].strip() in ("", "}", ")"):
                after += 1
            if CHECK.search(call[SLEEP.search(call).start() :]):
                result.append((index + 1, "sleep-then-check", said))
            elif after < len(lines) and CHECK.search(lines[after]):
                check = " ".join(said_in[after].split())
                result.append((index + 1, "sleep-then-check", f"{said} | {check}"))
        if any(0 < limit < SHORTEST for limit in limits_in(line)):
            result.append((index + 1, "short-limit", said))
        if FUNC.search(line):
            head, body, size = body_of(lines, index)
            asks = CONDITION.search(head.split("{")[0].rsplit(")", 1)[0])
            if asks and any(PAUSE.search(l) for l in body) and any(LOOP.search(l) for l in body):
                result.append((index + 1, "own-wait", said))
                helper_until = index + size + len(body) - 1
        if index > helper_until and polls(lines, index):
            result.append((index + 1, "own-wait", said))
    return result


def scan():
    names = subprocess.run(
        ["git", "ls-files", "-co", "--exclude-standard", "Tests"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.split("\n")
    for name in sorted(names):
        if name.endswith(".swift") and name != SHARED and os.path.exists(name):
            with open(name, encoding="utf-8") as file:
                for line, kind, said in found(file.read()):
                    yield name, line, kind, said


def known():
    counts = collections.Counter()
    if os.path.exists(KNOWN):
        with open(KNOWN, encoding="utf-8") as file:
            for line in file:
                if line.strip():
                    count, entry = line.rstrip("\n").split("\t", 1)
                    counts[entry] += int(count)
    return counts


def new_ones(waits, allowed):
    left = collections.Counter(allowed)
    fresh = []
    for name, line, kind, said in waits:
        entry = f"{kind}\t{name}\t{said}"
        if left[entry] > 0:
            left[entry] -= 1
        else:
            fresh.append((name, line, kind, said))
    return fresh, sum(left.values())


def self_test():
    cases = [
        ("try await Task.sleep(for: .milliseconds(50))\n#expect(done)", ["sleep-then-check"]),
        ("    usleep(500)\n}\n\ntry #require(done)", ["sleep-then-check"]),
        ("Thread.sleep(forTimeInterval: 1)\nstart()\n#expect(done)", []),
        ("#expect(await eventually(within: 5) { done })", ["short-limit"]),
        ("try rig.wait(atMost: 0.5)", ["short-limit"]),
        ("signal.wait(timeout: .now() + 10)", ["short-limit"]),
        ("signal.wait(timeout: .now() + .milliseconds(200))", ["short-limit"]),
        ("func wait(within seconds: Double = 8) {}", ["short-limit"]),
        ("@Test(.timeLimit(.minutes(1))) func a() {}", []),
        ("try await process.finish(within: 300)", []),
        ("let since = start(within: range)", []),
        ("#expect(try await staysFalse(for: .milliseconds(300)) { done })", []),
        (
            "func until(\n    _ ready: () async -> Bool\n) async throws {\n"
            "    while await !ready() {\n        try await Task.sleep(for: .seconds(1))\n    }\n}",
            ["own-wait"],
        ),
        (
            "func until(_ ready: () -> Bool) async throws {\n"
            "    try await waitUntil { ready() }\n}",
            [],
        ),
        (
            "func until(_ ready: () -> Bool) async {\n"
            "    while !ready() {\n        await Task.yield()\n    }\n}",
            ["own-wait"],
        ),
        ("while !rig.done {\n    usleep(5)\n}\nnext()", ["own-wait"]),
        ("for _ in 0..<200 where !done { await Task.yield() }", ["own-wait"]),
        ("while !Task.isCancelled {\n    usleep(5)\n}", []),
        ("let end = start.addingTimeInterval(5)", []),
        ("text(&rng, upTo: 30)", []),
        ("save(endedAt: Date().addingTimeInterval(1))", []),
        ("for _ in 0..<100 {\n    if done { break }\n    usleep(5)\n}", ["own-wait"]),
        ("for _ in 0..<100 {\n    push()\n    usleep(5)\n}", []),
        ("repeat {\n    usleep(5)\n} while !done", ["own-wait"]),
        ("while !done {\n" + "    step()\n" * 6 + "    usleep(5)\n}", []),
        (
            "    func until(\n        _ a: Int,\n        _ ready: () -> Bool\n    ) async {\n"
            "        while !ready() {\n            await Task.yield()\n        }\n    }\n"
            "    func other() {\n        while !done { usleep(5) }\n    }",
            ["own-wait", "own-wait"],
        ),
        ("while let item = items.next() {\n    use(item)\n}", []),
        ("try await Task.sleep(\n    for: .seconds(1)\n)\n#expect(done)", ["sleep-then-check"]),
        ("try await Task.sleep(for: .seconds(1)); #expect(done)", ["sleep-then-check"]),
        ("RunLoop.current.run(until: Date() + 1)\n#expect(done)", ["sleep-then-check"]),
        ("Thread.sleep(forTimeInterval: 1)\n#expect(done)", ["sleep-then-check"]),
        ("Darwin.sleep(1)\n#expect(done)", ["sleep-then-check"]),
        ("Foundation.sleep(1)\n#expect(done)", ["sleep-then-check"]),
        ("Darwin.usleep(5)\n#expect(done)", ["sleep-then-check"]),
        ("nanosleep(&time, nil)\n#expect(done)", ["sleep-then-check"]),
        ("try await ContinuousClock().sleep(for: .seconds(1))\n#expect(done)", ["sleep-then-check"]),
        ("RunLoop.main.run(mode: .default, before: soon)\n#expect(done)", ["sleep-then-check"]),
        ("run {\n    usleep(5)\n}\n)\n#expect(done)", ["sleep-then-check"]),
        ("await clock.sleep(1)\n#expect(done)", []),
        ("signal.wait(timeout: DispatchTime.now() + 5)", ["short-limit"]),
        ("signal.wait(timeout: .now() + .nanoseconds(5))", ["short-limit"]),
        ("try await rig.reach(within: Duration.seconds(5))", ["short-limit"]),
        ("try await rig.reach(upTo: .seconds(5))", ["short-limit"]),
        ("try await rig.wait(for: .seconds(5))", ["short-limit"]),
        ("request.timeoutInterval = 5", ["short-limit"]),
        ("let deadline = Date().addingTimeInterval(5)", ["short-limit"]),
        ("let limit = Date.now.addingTimeInterval(5)", ["short-limit"]),
        ("let until = Date() + 5", ["short-limit"]),
        ("let deadline: Date = Date() + 5", ["short-limit"]),
        ("wait(before: Date(timeIntervalSinceNow: 5))", ["short-limit"]),
        ("let end = ContinuousClock.now.advanced(by: .seconds(5))", ["short-limit"]),
        ("#expect(start.duration(to: .now) < .seconds(5))", ["short-limit"]),
        ("#expect(clock.measure { run() } < .seconds(5))", ["short-limit"]),
        ("signal.wait(wallTimeout: DispatchWallTime.now() + 5)", ["short-limit"]),
        ("signal.wait(timeout: .now() + DispatchTimeInterval.microseconds(5))", ["short-limit"]),
        ("@Test(.timeLimit(.seconds(30))) func a() {}", ["short-limit"]),
        ("let end = ContinuousClock.now + .seconds(5)", ["short-limit"]),
        ("#expect(Date().timeIntervalSince(started) < 2)", ["short-limit"]),
        ("#expect(ContinuousClock.now - started < .seconds(2))", ["short-limit"]),
        ("#expect(Date().timeIntervalSince(started) < 60)", []),
        ("try ProcessLock.withLock(timeout: 0) {}", []),
        ('#expect(text == "timeout: 5")', []),
    ]
    for text, wanted in cases:
        got = [kind for _, kind, _ in found(text)]
        if got != wanted:
            sys.exit(f"check-test-waits: self-test failed, wanted {wanted}, got {got}:\n{text}")
    wait = ("a.swift", 3, "short-limit", "x")
    entry = "short-limit\ta.swift\tx"
    one = collections.Counter({entry: 1})
    if new_ones([wait], one) != ([], 0) or new_ones([], one) != ([], 1):
        sys.exit("check-test-waits: self-test failed on a listed wait")
    if new_ones([wait, wait], one) != ([wait], 0):
        sys.exit("check-test-waits: self-test failed on a second copy of a listed wait")
    print("check-test-waits: self-test passed")


if sys.argv[1:] == ["--self-test"]:
    self_test()
elif sys.argv[1:] == ["--list"]:
    counts = collections.Counter(f"{kind}\t{name}\t{said}" for name, _, kind, said in scan())
    for entry in sorted(counts):
        print(f"{counts[entry]}\t{entry}")
elif sys.argv[1:]:
    sys.exit("usage: check-test-waits.sh [--self-test | --list]")
else:
    fresh, gone = new_ones(scan(), known())
    for name, line, kind, said in fresh:
        print(f"{name}:{line}: {SAY[kind]}\n    {said}")
    if fresh:
        sys.exit(f"check-test-waits: {len(fresh)} new wait(s) that can fail on a busy Mac")
    if gone:
        print(f"check-test-waits: {gone} entries in {KNOWN} are gone. Update it with --list")
PY
