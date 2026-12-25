"""Compare what speech costs in two builds of RecallBench, over made-up voices.

python3 -I bench/speech_quiet_run.py run   <main RecallBench> <new RecallBench> <work folder>
python3 -I bench/speech_quiet_run.py judge <work folder>

The work folder holds setup.json, voices (made by `RecallBench speech-voices <work folder>`) and
models. The builds take turns: main, new, new, main. The first run of each part and build is a
warm-up and isn't judged. Nothing is downloaded, played or recorded.
"""

import json
import os
import pathlib
import statistics
import subprocess
import sys

ROUNDS = {"speech-one-remark": 6, "speech-second-pass": 3, "speech-words": 2}
LIMIT = 900
MEMORY = 1.05
SAME_COST = 1.10
LESS_MEMORY = 0.75
LESS_WORK = 0.90
LESS_WRITTEN = 0.10
SAME_WAIT = 1.25


def once(program, part, work):
    home = work / "home"
    home.mkdir(exist_ok=True)
    environment = {
        "HOME": str(home),
        "CFFIXED_USER_HOME": str(home),
        "PATH": "/usr/bin:/bin",
        "TMPDIR": os.environ.get("TMPDIR", "/private/tmp"),
    }
    done = subprocess.run(
        [str(program), part, str(work)],
        env=environment,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=LIMIT,
    )
    if done.returncode:
        sys.exit(f"{part} ended with {done.returncode}\n{done.stdout[-1500:]}\n{done.stderr[-1500:]}")
    lines = done.stdout.splitlines()
    metrics = {}
    for line in lines:
        if line.startswith("METRIC "):
            _, name, value = line.split()
            metrics[name] = float(value)
    return {
        "metrics": metrics,
        "answers": [line for line in lines if line.startswith("ANSWER")],
        "setup": [line for line in lines if line.startswith("SETUP")],
    }


def on_power():
    said = subprocess.run(["/usr/bin/pmset", "-g", "batt"], capture_output=True, text=True).stdout
    return "AC Power" in said


def run(main, new, work):
    programs = {"main": pathlib.Path(main).resolve(), "new": pathlib.Path(new).resolve()}
    work = pathlib.Path(work).resolve()
    results = work / "results.jsonl"
    if results.exists():
        sys.exit("results.jsonl is already there, and a run is never repeated over it")
    with results.open("x") as out:
        for part, rounds in ROUNDS.items():
            for number in range(rounds + 1):
                order = ["main", "new"] if number == 0 else ["main", "new", "new", "main"]
                for place, build in enumerate(order):
                    if not on_power():
                        sys.exit("not on power")
                    load = os.getloadavg()[0]
                    row = once(programs[build], part, work)
                    row |= {"part": part, "round": number, "place": place, "build": build}
                    row["load"] = load
                    out.write(json.dumps(row) + "\n")
                    out.flush()
                    print(part, number, build, row["metrics"], f"load {load:.1f}", flush=True)
    judge(work)


def pairs(rows, part, metric):
    found = []
    for number in range(1, ROUNDS[part] + 1):
        values = {"main": [], "new": []}
        for row in rows:
            if row["part"] == part and row["round"] == number:
                values[row["build"]].append(row["metrics"][metric])
        if len(values["main"]) != 2 or len(values["new"]) != 2:
            sys.exit(f"{part} round {number} is not complete")
        found.append(values)
    return found


def compare(rows, part, metric):
    rounds = pairs(rows, part, metric)
    main = statistics.median(statistics.mean(one["main"]) for one in rounds)
    new = statistics.median(statistics.mean(one["new"]) for one in rounds)
    ratios = [statistics.mean(one["new"]) / max(statistics.mean(one["main"]), 1e-9) for one in rounds]
    itself = max(max(one["main"]) / max(min(one["main"]), 1e-9) for one in rounds)
    return {
        "main": main,
        "new": new,
        "ratio": statistics.median(ratios),
        "worst": max(ratios),
        "itself": itself,
    }


def judge(work):
    rows = [json.loads(line) for line in (pathlib.Path(work) / "results.jsonl").open()]
    if len({json.dumps(row["setup"]) for row in rows}) != 1 or not rows[0]["setup"]:
        sys.exit("the runs used different setups")
    checks = []
    for part in ROUNDS:
        answers = {
            build: {json.dumps(row["answers"]) for row in rows if (row["part"], row["build"]) == (part, build)}
            for build in ("main", "new")
        }
        steady = len(answers["main"]) == 1 and answers["main"] != {"[]"}
        checks.append((f"{part}: main gives the same answers every time", steady))
        checks.append((f"{part}: same answers in both", steady and answers["main"] == answers["new"]))
        memory = compare(rows, part, "peak_mb")
        checks.append((f"{part}: highest memory not above main's", memory["ratio"] <= max(MEMORY, memory["itself"])))
        print(f"{part} peak_mb {memory}")

    def cost(part, metric, most):
        seen = compare(rows, part, metric)
        print(f"{part} {metric} {seen}")
        checks.append((f"{part}: {metric} at most {most:.0%} of main's", seen["ratio"] <= most))
        return seen

    for metric, most in (("peak_mb", LESS_MEMORY), ("remark_cpu_ms", LESS_WORK)):
        seen = cost("speech-one-remark", metric, most)
        checks.append((f"speech-one-remark: {metric} lower in every round, by more than main's own swing", seen["worst"] * seen["itself"] < 1))
    before = compare(rows, "speech-one-remark", "remark_peak_before_mb")
    print(f"speech-one-remark remark_peak_before_mb {before}")
    passes = {build: {row["metrics"]["remark_passes"] for row in rows if (row["part"], row["build"]) == ("speech-one-remark", build)} for build in ("main", "new")}
    checks.append(("speech-one-remark: one pass in main, none in the new build", passes == {"main": {1.0}, "new": {0.0}}))
    cost("speech-second-pass", "second_passes", 0.7)
    cost("speech-second-pass", "remarks_cpu_ms", 1.0)
    cost("speech-words", "words_passes", 1.0)
    two = compare(rows, "speech-second-pass", "two_line_passes")
    checks.append(("speech-second-pass: every pass that can change a name still runs", two["main"] == two["new"] > 0))
    cost("speech-words", "words_cpu_ms", SAME_COST)
    cost("speech-words", "words_pass_ms", SAME_WAIT)
    cost("speech-words", "words_pass_written_mb", LESS_WRITTEN)
    written = compare(rows, "speech-one-remark", "remark_pass_written_mb")
    print(f"speech-one-remark remark_pass_written_mb {written}")
    checks.append(("speech-one-remark: main writes for its pass, the new build under 1 MB", written["main"] > 1 > written["new"]))
    print("highest load", max(row["load"] for row in rows))
    for name, passed in checks:
        print("PASS" if passed else "FAIL", name)
    if not all(passed for _, passed in checks):
        sys.exit(2)
    print("ALL PASSED")


if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "run":
        run(*sys.argv[2:])
    elif len(sys.argv) == 3 and sys.argv[1] == "judge":
        judge(sys.argv[2])
    else:
        sys.exit(__doc__)
