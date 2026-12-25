"""Compare three ways of the second speaker pass on one Mac: main, skip (left out when it can't
change a name) and both (skip, and loaded without the graphics chip).

python3 -I bench/speech_ways.py                 build, measure and judge, in $RUNNER_TEMP only
python3 -I bench/speech_ways.py judge <folder>  judge results.json again

It loads models and keeps a Mac busy, so it only runs on a cloud Mac: GITHUB_ACTIONS is "true" and
macOS says it's a virtual machine. Anywhere else it stops before it builds, copies or loads anything.
There is no way around that, not even for a trial. Only `judge` works everywhere: it reads one file.

Voices are made up with `say`. The speaker models come from Hugging Face,
FluidInference/speaker-diarization-coreml, at the version FluidAudio asks for. Nothing is recorded.

The rule, written before any run:
 Names, main and both on the same 20 made-up talks, against who really speaks:
  0. main names at least 75% of the lines right, otherwise names are "not shown"
  1. both: at least as many right as main, less 1% of the lines. Talks up to 90 seconds, and talks
     of 3 or 4 people: less 3% of the group's lines. Wrong names: at most 1% of the lines more
  2. no talk loses more than 10% of its lines, or 2 lines if that's more
  3. not more passes without a result
  4. skip names every line as main does, because it loads the same way
 Loads, middle of 8 runs a way, taking turns, for a remark of 7 seconds and for 10 minutes:
  5. both writes at most 10% of what main writes. If main writes under 5 MB for each load, the
     fault doesn't show on this Mac, and writes are "not shown"
  6. highest memory of the program at most main's
  7. processor time at most 110% and waiting time at most 125% of main's
  8. 10 minutes: load and pass take at most 5 seconds in every run. If main's middle run already
     takes longer, both may take as long as main's slowest
  If main differs from itself by more than 10% in processor time or 25% in waiting between the
  first and second half of its runs, point 7 is "not shown"
 Ten remarks with a made-up speech engine:
  9. skip and both: at most 70% of main's passes, every pass over two lines still there, and the
     same speakers for every line
 A win here needs all points passed and none "not shown". This Mac has no speech chip, so points 6,
 7 and 8 say nothing about Macs that have one.
"""

import json
import os
import pathlib
import platform
import re
import shutil
import statistics
import subprocess
import sys
import time
import traceback

SOURCES = {
    "main": "d6091f5c5a612daab7bbea7dfa191b7e22c2c520",
    "skip": "c048a92fe4cc2ce8dcaa5fb9c3684d1841380fdd",
    "both": "2db9416383802e10969091ecb8592c4768fa8403",
}
MODELS = "d36a4b973af5f463c9d1b6dc035f0d890ae5543e3f6614e540772d826ddc2251"
VOICES = ["Samantha", "Daniel", "Karen", "Moira", "Rishi", "Tessa", "Fred", "Tara", "Kathy", "Ralph"]
LONGEST = 40 * 60
MEMORY = 6.5 * 2**30
FREE = 15e9
BEGAN = time.monotonic()
CHECKS = []


def left():
    return LONGEST - (time.monotonic() - BEGAN)


def stop(why):
    print(f"STOPPED: {why}")
    print(f"CHECKS: {len(CHECKS) + 1} ran, {sum(state == 'FAIL' for state, _ in CHECKS) + 1} failed")
    sys.exit(1)


def check(name, good):
    CHECKS.append(("NOT SHOWN" if good is None else "PASS" if good else "FAIL", name))


def call(command, most, **more):
    seconds = min(most, left())
    if seconds < 5:
        stop("out of time")
    try:
        done = subprocess.run(
            [str(word) for word in command], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, errors="replace", timeout=seconds, **more)
    except subprocess.TimeoutExpired:
        stop(f"{pathlib.Path(str(command[0])).name} took longer than {seconds:.0f} s")
    if done.returncode:
        stop(f"{' '.join(map(str, command))[:120]} ended with {done.returncode}\n{done.stdout[-2500:]}")
    return done.stdout


def ask(*command):
    return subprocess.run(command, capture_output=True, text=True, timeout=60).stdout.strip()


def lock():
    virtual = ask("/usr/sbin/sysctl", "-n", "kern.hv_vmm_present")
    if os.environ.get("GITHUB_ACTIONS") != "true" or virtual != "1":
        stop("only on a cloud Mac")


def build(source, work, ways=("both", "skip", "main")):
    lock()
    code = work / "code"
    code.mkdir()
    pack = subprocess.run(["git", "-C", source, "archive", "HEAD"], capture_output=True, check=True)
    subprocess.run(["/usr/bin/tar", "-xf", "-", "-C", code], input=pack.stdout, check=True)
    call(["git", "init", "-q", code], 60)
    patches = {"both": None, "skip": "skip.patch", "main": "main.patch"}
    shutil.copytree(code / "Sources", work / "sources", symlinks=True)
    for way in ways:
        shutil.rmtree(code / "Sources")
        shutil.copytree(work / "sources", code / "Sources", symlinks=True)
        if patches[way]:
            call(["git", "-C", code, "apply", code / "bench/speech-ways" / patches[way]], 60)
        call(["git", "-C", code, "add", "-A", "-f", "Sources"], 60)
        tree = call(["git", "-C", code, "write-tree", "--prefix=Sources/"], 60).strip()
        if tree != SOURCES[way]:
            stop(f"{way} isn't the code it should be: {tree}")
        began = time.monotonic()
        base = ["swift", "build", "--package-path", code, "--scratch-path", work / "build", "-c", "release"]
        call([*base, "--product", "RecallBench"], 25 * 60)
        made = pathlib.Path(call([*base, "--show-bin-path"], 120).strip().splitlines()[-1])
        place = work / "programs" / way
        place.mkdir(parents=True)
        shutil.copy2(made / "RecallBench", place)
        for more in [*made.glob("*.framework"), *made.glob("*.dylib"), *made.glob("*.bundle")]:
            copy = shutil.copytree if more.is_dir() else shutil.copy2
            copy(more, place / more.name, **({"symlinks": True} if more.is_dir() else {}))
        print(f"BUILT {way}, sources {tree}, {time.monotonic() - began:.0f} s", flush=True)
    programs = {(work / "programs" / way / "RecallBench").read_bytes() for way in ways}
    if len(programs) != len(ways):
        stop("two of the programs are the same")


def bench(work, way, part, most=600):
    lock()
    program = work / "programs" / way / "RecallBench"
    home = work / "homes" / ("fetch" if part == "speech-fetch" else way)
    home.mkdir(parents=True, exist_ok=True)
    (work / "tmp").mkdir(exist_ok=True)
    environment = {
        "HOME": str(home), "CFFIXED_USER_HOME": str(home), "PATH": "/usr/bin:/bin",
        "TMPDIR": str(work / "tmp"),
    }
    text = call([program, part, work], most, env=environment)
    if part in ("speech-fetch", "speech-names", "speech-loads") and f"DONE {part}" not in text:
        stop(f"{way} {part} gave no result")
    return text


def prepare(source, work):
    lock()
    listed = ask("/usr/bin/say", "-v", "?")
    known = [
        voice for voice in VOICES
        if any(re.match(rf"{voice}( \(.*\))? +en_", line) for line in listed.splitlines())
    ][:8]
    print("VOICES", ", ".join(known))
    if len(known) < 6:
        stop("this Mac has fewer than six of the voices")
    names = json.loads((source / "bench/speech-names.json").read_text())
    names["voices"] = known
    (work / "names.json").write_text(json.dumps(names))
    (work / "names").mkdir()
    for number, voice in enumerate(known):
        for place, sentence in enumerate(names["sentences"]):
            file = work / "names" / f"{number}-{place}.wav"
            call(["/usr/bin/say", "-v", voice, "--file-format=WAVE", "--data-format=LEF32@16000",
                  "-o", file, sentence], 60)
    setup = json.loads((source / "bench/speech-practice.json").read_text())
    setup["voice"] = known[0]
    for number, line in enumerate(setup["wordLines"]):
        line["voice"] = known[number % 2]
    (work / "setup.json").write_text(json.dumps(setup))
    if len({file.read_bytes() for file in (work / "names").glob("*-0.wav")}) != len(known):
        stop("two of the voices sound the same")
    bench(work, "main", "speech-voices")
    bench(work, "main", "speech-fetch")
    folder = work / "homes/fetch/Library/Application Support/FluidAudio/Models/speaker-diarization"
    listing = call(["/bin/bash", "-c", "find *.mlmodelc plda-parameters.json -type f | LC_ALL=C sort "
                    "| xargs shasum -a 256 | shasum -a 256"], 60, cwd=folder).split()[0]
    print("MODELS", listing)
    if listing != MODELS:
        stop("the speaker models aren't the ones this was written for")
    (work / "models").mkdir()
    shutil.copytree(folder, work / "models/speaker-diarization", symlinks=True)


def numbers(text, word):
    rows = []
    for line in text.splitlines():
        if line.startswith(word + " "):
            _, name, *rest = line.split()
            rows.append({"name": name, **{key: float(value) for key, value in zip(rest[::2], rest[1::2])}})
    return rows


def measure(work):
    lock()
    seen = {"loads": [], "names": {}, "named": {}, "passes": {}}

    def keep():
        (work / "results.json").write_text(json.dumps(seen))

    for way in ("main", "both"):
        text = bench(work, way, "speech-loads")
        print(f"WARM-UP {way}, not judged\n{text}", flush=True)
    for turn in range(4):
        for way in ("main", "both", "both", "main"):
            text = bench(work, way, "speech-loads")
            rows = numbers(text, "LOAD")
            seen["loads"].append({"way": way, "turn": turn, "load": os.getloadavg()[0], "rows": rows})
            print(f"LOADS {turn} {way}\n" + "\n".join(l for l in text.splitlines() if l.startswith("LOAD")), flush=True)
            keep()
    for way in SOURCES:
        text = bench(work, way, "speech-second-pass")
        metrics = dict(re.findall(r"^METRIC (\S+) (\S+)$", text, re.M))
        answer = [line for line in text.splitlines() if line.startswith("ANSWER")]
        seen["passes"][way] = {"metrics": metrics, "answer": answer}
        print("PASSES", way, metrics, answer, flush=True)
        keep()
    for way in ("main", "both", "skip"):
        text = bench(work, way, "speech-names", 900)
        seen["names"][way] = numbers(text, "TALK")
        seen["named"][way] = [line for line in text.splitlines() if line.startswith("NAMED ")]
        print(f"NAMES {way}\n" + "\n".join(l for l in text.splitlines() if l.startswith(("TALK", "NAMED"))), flush=True)
        keep()


def judge(work):
    seen = json.loads((work / "results.json").read_text())
    main, both, skip = (seen["names"].get(way, []) for way in ("main", "both", "skip"))
    if not len(main) == len(both) == len(skip) == 20:
        stop("the names aren't complete")
    keys = ("name", "seconds", "people", "lines")
    if any(a[key] != b[key] or a[key] != c[key] for a, b, c in zip(main, both, skip) for key in keys):
        stop("the ways heard different talks")

    named = seen["named"]
    if any(len(named.get(way, [])) != 20 for way in SOURCES):
        stop("the names of the single lines aren't complete")

    def total(rows, key):
        return sum(row[key] for row in rows)

    lines = total(main, "lines")
    for way, rows in (("main", main), ("skip", skip), ("both", both)):
        print(f"NAMES {way}: " + ", ".join(f"{key} {total(rows, key):.0f}" for key in ("right", "wrong", "missing", "failed")) + f" of {lines:.0f}")
    shown = total(main, "right") >= 0.75 * lines
    check("0 main names at least 75% of the lines right", True if shown else None)

    def names(name, good):
        check(name, good if shown else None)

    def enough(name, wanted, share):
        rows = [(a, b) for a, b in zip(main, both) if a["failed"] == 0 and wanted(a)]
        old, new, all_lines = (sum(row[k][key] for row in rows) for k, key in ((0, "right"), (1, "right"), (0, "lines")))
        names(f"1 {name}: {new:.0f} right, main {old:.0f}, of {all_lines:.0f}", bool(rows) and new >= old - share * all_lines)

    enough("all talks", lambda row: True, 0.01)
    enough("talks up to 90 seconds", lambda row: row["seconds"] <= 90, 0.03)
    enough("talks of 3 or 4 people", lambda row: row["people"] >= 3, 0.03)
    names("1 wrong names", total(both, "wrong") <= total(main, "wrong") + 0.01 * lines)
    names("2 no talk much worse", all(a["right"] - b["right"] <= max(2, 0.1 * a["lines"]) for a, b in zip(main, both)))
    names("3 not more passes without a result", total(both, "failed") <= total(main, "failed"))
    check("4 skip names every line as main does", main == skip and named["main"] == named["skip"])

    loads = {way: [run for run in seen["loads"] if run["way"] == way] for way in ("main", "both")}
    if any(len(runs) != 8 or any(len(run["rows"]) != 3 for run in runs) for runs in loads.values()):
        stop("the loads aren't complete")
    peak = {way: statistics.median(run["rows"][-1]["highest_mb"] for run in runs) for way, runs in loads.items()}
    neural = max(run["rows"][-1]["neural_mb"] for runs in loads.values() for run in runs)
    print(f"MEMORY main {peak['main']:.0f} MB, both {peak['both']:.0f} MB, speech chip at most {neural:.0f} MB")
    check("6 highest memory", peak["both"] <= peak["main"])
    for name, place in (("remark", 1), ("long", 2)):
        def values(way, find):
            return [find(run["rows"][place]) for run in loads[way]]

        def wrote(row):
            return row["written_load"] + row["written_pass"]

        def waited(row):
            return row["load_ms"] + row["pass_ms"]

        def middle(way, find):
            return statistics.median(values(way, find))

        def cpu(row):
            return row["cpu_ms"]

        for way in ("main", "both"):
            print(f"{name} {way}: written {middle(way, wrote):.1f} MB, at a load {middle(way, lambda row: row['written_load']):.1f} MB, "
                  f"waiting {middle(way, waited):.0f} ms, processor {middle(way, cpu):.0f} ms")
        shows = middle("main", lambda row: row["written_load"]) >= 5
        check(f"5 {name}: written", middle("both", wrote) <= 0.1 * middle("main", wrote) if shows else None)

        def steady(find, most):
            old = values("main", find)
            halves = [statistics.median(old[:4]), statistics.median(old[4:])]
            return max(halves) <= most * min(halves)

        calm = steady(cpu, 1.10) and steady(waited, 1.25)
        check(f"7 {name}: processor time", middle("both", cpu) <= 1.10 * middle("main", cpu) if calm else None)
        check(f"7 {name}: waiting time", middle("both", waited) <= 1.25 * middle("main", waited) if calm else None)
        if name == "long":
            old, new = values("main", waited), values("both", waited)
            most = max(old) if statistics.median(old) > 5_000 else 5_000
            check(f"8 long: slowest {max(new):.0f} ms, at most {most:.0f}", max(new) <= most)

    passes = seen["passes"]
    count = {way: float(passes[way]["metrics"]["second_passes"]) for way in SOURCES}
    two = {way: float(passes[way]["metrics"]["two_line_passes"]) for way in SOURCES}
    print("PASSES", count, "over two lines", two)
    for way in ("skip", "both"):
        check(f"9 {way}: at most 70% of the passes", 0 < count[way] <= 0.7 * count["main"])
        check(f"9 {way}: passes over two lines", two[way] == two["main"] > 0)
        same = passes[way]["answer"] == passes["main"]["answer"] != []
        check(f"9 {way}: same speakers", same)
    for state, name in CHECKS:
        print(state, name)
    states = [state for state, _ in CHECKS]
    if "FAIL" in states:
        print("RESULT: NOT A WIN")
    elif "NOT SHOWN" in states:
        print("RESULT: NOTHING FAILED, BUT NOT ALL SHOWN")
    else:
        print("RESULT: WIN")
    failed = states.count("FAIL")
    print(f"CHECKS: {len(states)} ran, {failed} failed")
    sys.exit(1 if failed else 0)


def start(name):
    lock()
    work = pathlib.Path(os.environ["RUNNER_TEMP"]).resolve() / name
    memory = int(ask("/usr/sbin/sysctl", "-n", "hw.memsize"))
    free = shutil.disk_usage(work.parent).free
    print(f"MAC {ask('/usr/sbin/sysctl', '-n', 'hw.model')}, {ask('/usr/sbin/sysctl', '-n', 'machdep.cpu.brand_string')}, "
          f"{os.cpu_count()} cores, {memory / 2**30:.0f} GB memory, macOS {platform.mac_ver()[0]}, {free / 1e9:.0f} GB free")
    if memory < MEMORY:
        stop("too little memory")
    if free < FREE:
        stop("too little free space")
    work.mkdir()
    return work


def run():
    lock()
    source = pathlib.Path(__file__).resolve().parent.parent
    work = start("speech-ways")
    build(source, work)
    prepare(source, work)
    print(f"READY after {(time.monotonic() - BEGAN) / 60:.0f} min", flush=True)
    measure(work)
    print(f"MEASURED after {(time.monotonic() - BEGAN) / 60:.0f} min")
    judge(work)


def whole(step):
    try:
        step()
    except Exception:
        traceback.print_exc(file=sys.stdout)
        stop("the script itself failed, so nothing is shown")


if __name__ == "__main__":
    if sys.argv[1:2] == ["judge"] and len(sys.argv) == 3:
        whole(lambda: judge(pathlib.Path(sys.argv[2])))
    elif len(sys.argv) == 1:
        whole(run)
    else:
        sys.exit(__doc__)
