import array, difflib, json, math, os, pathlib, re, subprocess, sys, time, wave

if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
work, recall, here = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(__file__).resolve().parent
RATE, FRAME, RUN = 16000, 480, 3
MODEL = sys.argv[3]
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12"}
began, reads = time.time(), 0


def plain(text):
    return [SAME.get(word, word) for word in re.sub(r"[^a-z0-9' ]+", " ", text.lower().replace("’", "'")).split()]


def heard(sound):
    global reads
    reads += 1
    file = work / "piece.wav"
    with wave.open(str(file), "wb") as out:
        out.setparams((1, 2, RATE, 0, "NONE", ""))
        out.writeframes(sound)
    done = subprocess.run([recall, "transcribe", str(file), "--no-speakers", "--json", *(["--multilingual"] if MODEL == "multilingual" else [])], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=900)
    file.unlink()
    if done.returncode:
        raise SystemExit("NOT READ " + (done.stdout + done.stderr)[-300:])
    return plain(" ".join(json.loads(f'"{text}"') for text in re.findall(r'"text"\s*:\s*"((?:[^"\\]|\\.)*)"', done.stdout)))


spoken = json.loads((here / "spoken.json").read_text())
voices = []
for piece in [spoken["opener"], *spoken["pieces"]]:
    file = work / piece["id"]
    subprocess.run(["/usr/bin/say", "-v", piece["voice"], "-o", f"{file}.aiff", piece["text"]], check=True, timeout=120)
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1", f"{file}.aiff", f"{file}.wav"], check=True, timeout=60)
    with wave.open(f"{file}.wav") as one:
        voices.append((piece["id"], plain(piece["text"]), one.readframes(one.getnframes())))


def speech(pause):
    sound, words = b"", []
    for name, said, part in voices:
        start, length = len(sound) / 2 / RATE, len(part) / 2 / RATE
        words += [(start + length * (n + 0.5) / len(said), word, name) for n, word in enumerate(said)]
        sound += part + b"\0\0" * round(pause * RATE)
    return sound, words, len(sound) / 2 / RATE


def cut(sound, start, end):
    return sound[2 * round(start * RATE):2 * round(end * RATE)]


def gone(sound, words, start, end, found=None):
    """Runs of at least three spoken words that a piece lacks, with their time from the piece's start."""
    inside = [one for one in words if start + 0.4 <= one[0] <= end - 0.4]
    found = heard(cut(sound, start, end)) if found is None else found
    runs = []
    for kind, a, b, c, d in difflib.SequenceMatcher(None, [one[1] for one in inside], found, autojunk=False).get_opcodes():
        if kind != "equal" and (b - a) - (d - c) >= RUN:
            runs.append((inside[a][0] - start, inside[b - 1][0] - start, (b - a) - (d - c), " ".join(one[1] for one in inside[a:b])))
    return runs, len(inside)


def alone(sound, words, start, end, run):
    """Whether the model reads the same words from a short piece of the same sound."""
    a, b = max(start, start + run[0] - 5), start + run[1] + 0.8
    found = heard(cut(sound, a, b))
    return sum(word in found for word in run[3].split())


def cuts(sound):
    """Where Recall's own rules cut: at a pause of 0.3 s after 20 s, otherwise at 30 s."""
    levels = array.array("h", sound)
    floor, quiet, length, start, places = None, 0, 0, 0, [0]
    for n in range(0, len(levels) - FRAME, FRAME):
        frame = levels[n:n + FRAME]
        level = 20 * math.log10(max(1e-6, math.sqrt(sum(one * one for one in frame) / FRAME) / 32768))
        base = level if floor is None else floor
        floor = min(level, base + 0.1)
        quiet = 0 if level > -55 and level > base + 10 else quiet + 1
        length += 1
        if quiet * 0.03 >= 0.3 and length * 0.03 >= 20 or length * 0.03 >= 30:
            places.append((n + FRAME) / RATE)
            quiet = length = 0
    return places


def through(name, sound, words, places, whole):
    lost = said = 0
    at_end = total = 0
    for a, b in zip(places, [*places[1:], whole]):
        if b - a < 1:
            continue
        runs, count = gone(sound, words, a, b)
        said += count
        for run in runs:
            good = alone(sound, words, a, b, run)
            real = good >= 0.7 * len(run[3].split())
            print("  LOST", MODEL, name, f"piece {a:.1f} to {b:.1f} ({b - a:.1f} s)", f"| {b - a - run[1]:.1f} s before its end |", run[2], "words:", run[3][:160], "| read from a short piece:", good, "" if real else "NOT COUNTED, the model doesn't read them there either", flush=True)
            if real:
                lost, total = lost + run[2], total + 1
                at_end += b - a - run[1] < 6
    return lost, said, total, at_end


sound, words, whole = speech(0.3)
goats = max(at for at, _, name in words if name == "long-08") + 0.3
print("SPOKEN", MODEL, len(words), "words in", round(whole, 1), "s", flush=True)
for shift in (-0.9, -0.6, -0.3, 0, 0.3):
    end = goats + shift
    runs, _ = gone(sound, words, end - 30, end)
    print("SAME PLACE", MODEL, f"piece of 30 s that ends at {end:.1f} | lost:", [(round(30 - run[1], 1), run[3]) for run in runs] or "nothing", flush=True)
for length in (15, 20, 22, 25, 26, 27, 28, 29, 29.5, 30):
    bad, pieces, places = 0, 0, []
    for step in range(6 if MODEL == "english" else 3):
        end = 32 + step * (17.3 if MODEL == "english" else 34.6)
        if end > whole or time.time() > began + 1500:
            continue
        runs, _ = gone(sound, words, end - length, end)
        pieces += 1
        bad += bool(runs)
        places += [f"{length - run[1]:.1f} s before the end: {run[2]} words" for run in runs]
    print("LENGTH", MODEL, length, "s |", bad, "of", pieces, "pieces lose 3 or more words in a row |", places or "nothing", flush=True)
for name, pause in (("without a pause", 0.0), ("pauses of 0.3 s", 0.3), ("pauses of 0.8 s", 0.8)):
    sound, words, whole = speech(pause)
    lost = said = total = at_end = 0
    seconds = 0
    for start in ((0, 7, 14, 21) if MODEL == "english" else (0, 14)):
        if time.time() > began + 1900:
            print("NO TIME for", name, start, flush=True)
            continue
        part = cut(sound, start, whole)
        moved = [(at - start, word, one) for at, word, one in words if at > start]
        a, b, c, d = through(f"{name}, from {start} s", part, moved, cuts(part), whole - start)
        lost, said, total, at_end, seconds = lost + a, said + b, total + c, at_end + d, seconds + whole - start
    if seconds:
        print("RECALL'S OWN CUTS", MODEL, name, "| lost", lost, "of", said, "words, in", total, "places,", at_end, "of them in the last 6 s of a piece | per 10 minutes", round(lost * 600 / seconds, 1), "words | piece lengths from 0 s", [round(b - a, 1) for a, b in zip(cuts(sound), cuts(sound)[1:])], flush=True)
print("DONE", MODEL, "reads", reads, "in", round(time.time() - began), "s", flush=True)
