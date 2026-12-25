"""Compare main with the skipped second speaker pass on one Mac, taking turns.

python3 -I bench/speech_skip.py                 build, measure and judge, in $RUNNER_TEMP only
python3 -I bench/speech_skip.py judge <folder>  judge skip.json again

Everything that builds or loads a model is in speech_ways.py and only runs on a cloud Mac.
Ten made-up remarks, some with one line and some with two, go through Recall's own pipeline with
its real speaker models and a made-up speech engine. One warm-up a version isn't judged. Then six
rounds of main, skip, skip, main, each in a new process.

skip is the final commit e923675c2 as it is, main is d19869ebb. The first run of this script, on
December 25, compared febbb852b, which didn't look for missing model files yet.

The rule is the one of that first run, unchanged. It was written before that run, but after skip
numbers from one unplanned run were seen. 90% and 105% come from speech_quiet_run.py, written the day before. There, 90% is the
limit for one remark, and these ten remarks had 100%:
 1. main names every remark the same in all its runs, and skip names them as main does
 2. skip runs at most 70% of main's passes, and every pass over two lines
 3. processor time: the middle of the six rounds at most 90% of main's, and less in every round
 4. waiting time: the middle of the rounds not above main's
 5. highest memory of the program at most 105% of main's
 6. written: the middle of the rounds not above main's
 If the middle of main's first six runs and the middle of its last six differ by more than 10% in
 processor time or 25% in waiting time, 3 or 4 is "not shown".
 The run is invalid if skip doesn't look for missing files once for every pass it leaves out.
 A win needs every point passed and none "not shown". Lower memory may only be claimed if the
 middle of the rounds is at most 75% of main's.
"""

import importlib.util
import json
import os
import pathlib
import re
import statistics
import sys
import time

ROUNDS = 6
ORDER = ("main", "skip", "skip", "main")
HERE = pathlib.Path(__file__).resolve().parent
found = importlib.util.spec_from_file_location("speech_ways", HERE / "speech_ways.py")
ways = importlib.util.module_from_spec(found)
sys.dont_write_bytecode = True
found.loader.exec_module(ways)
ways.LONGEST = 28 * 60


def once(work, way):
    text = ways.bench(work, way, "speech-second-pass", 240)
    metrics = {name: float(value) for name, value in re.findall(r"^METRIC (\S+) (\S+)$", text, re.M)}
    answer = [line for line in text.splitlines() if line.startswith("ANSWER")]
    return {"way": way, "metrics": metrics, "answer": answer, "load": os.getloadavg()[0]}


def measure(work):
    ways.lock()
    runs = []
    for way in ("main", "skip"):
        print("WARM-UP, not judged", once(work, way), flush=True)
    for number in range(ROUNDS):
        for way in ORDER:
            row = {"round": number, **once(work, way)}
            runs.append(row)
            (work / "skip.json").write_text(json.dumps(runs))
            print("RUN", number, way, {key: round(value, 1) for key, value in row["metrics"].items()},
                  f"load {row['load']:.1f}", flush=True)


def judge(work):
    check = ways.check
    runs = json.loads((work / "skip.json").read_text())
    if [(run["round"], run["way"]) for run in runs] != [(n, way) for n in range(ROUNDS) for way in ORDER]:
        ways.stop("the runs aren't complete")
    split = {way: [run for run in runs if run["way"] == way] for way in ("main", "skip")}

    def rounds(way, key):
        return [statistics.mean(run["metrics"][key] for run in split[way] if run["round"] == number) for number in range(ROUNDS)]

    def compare(key):
        old, new = rounds("main", key), rounds("skip", key)
        middle = statistics.median(old), statistics.median(new)
        every = [run["metrics"][key] for run in split["main"]]
        halves = statistics.median(every[:ROUNDS]), statistics.median(every[ROUNDS:])
        swing = max(halves) / max(min(halves), 1e-9)
        print(f"{key}: main {middle[0]:.1f}, skip {middle[1]:.1f}, main against itself {swing:.2f}, "
              f"rounds main {[round(x, 1) for x in old]} skip {[round(x, 1) for x in new]}")
        return old, new, middle, swing

    answers = {way: {json.dumps(run["answer"]) for run in split[way]} for way in split}
    steady = len(answers["main"]) == 1 and answers["main"] != {"[]"}
    check("1 main names every remark the same each time", steady)
    check("1 skip names them as main does", steady and answers["skip"] == answers["main"])
    count = {way: {run["metrics"]["second_passes"] for run in split[way]} for way in split}
    two = {way: {run["metrics"]["two_line_passes"] for run in split[way]} for way in split}
    print("passes", count, "over two lines", two)
    looks = {way: {run["metrics"]["looks"] for run in split[way]} for way in split}
    longest = max(run["metrics"]["longest_look_ms"] for run in split["skip"])
    print("looks for missing files", looks, f"longest {longest:.2f} ms")
    if len(count["main"]) != 1 or len(count["skip"]) != 1 or looks != {"main": {0.0}, "skip": {min(count["main"]) - min(count["skip"])}}:
        ways.stop("the looks for missing files weren't measured")
    check("2 at most 70% of the passes", 0 < max(count["skip"]) <= 0.7 * min(count["main"]))
    check("2 every pass over two lines", two["skip"] == two["main"] and len(two["main"]) == 1 and min(two["main"]) > 0)
    old, new, middle, swing = compare("remarks_cpu_ms")
    calm = swing <= 1.10
    check("3 processor time at most 90%", middle[1] <= 0.9 * middle[0] if calm else None)
    check("3 less processor time in every round", all(b < a for a, b in zip(old, new)) if calm else None)
    _, _, middle, swing = compare("remarks_wall_ms")
    check("4 waiting time not above main's", middle[1] <= middle[0] if swing <= 1.25 else None)
    _, _, middle, _ = compare("peak_mb")
    check("5 highest memory at most 105%", middle[1] <= 1.05 * middle[0])
    print("LOWER MEMORY", "may be claimed" if middle[1] <= 0.75 * middle[0] else "may NOT be claimed")
    _, _, middle, _ = compare("remarks_written_mb")
    check("6 written not above main's", middle[1] <= middle[0])
    print(f"busiest load {max(run['load'] for run in runs):.1f}")
    for state, name in ways.CHECKS:
        print(state, name)
    states = [state for state, _ in ways.CHECKS]
    failed = states.count("FAIL")
    shown = "NOT SHOWN" not in states
    print("RESULT:", "NOT A WIN" if failed else "WIN" if shown else "NOTHING FAILED, BUT NOT ALL SHOWN")
    print(f"CHECKS: {len(states)} ran, {failed} failed")
    sys.exit(1 if failed else 0)


def run():
    ways.lock()
    work = ways.start("speech-skip")
    ways.build(HERE.parent, work, ("skip", "main"))
    ways.prepare(HERE.parent, work)
    print(f"READY after {(time.monotonic() - ways.BEGAN) / 60:.0f} min", flush=True)
    measure(work)
    print(f"MEASURED after {(time.monotonic() - ways.BEGAN) / 60:.0f} min")
    judge(work)


if __name__ == "__main__":
    if sys.argv[1:2] == ["judge"] and len(sys.argv) == 3:
        ways.whole(lambda: judge(pathlib.Path(sys.argv[2])))
    elif len(sys.argv) == 1:
        ways.whole(run)
    else:
        sys.exit(__doc__)
