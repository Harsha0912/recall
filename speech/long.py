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


def louder(sound, factor):
    values = array.array("h", sound)
    return array.array("h", (max(-32768, min(32767, round(one * factor))) for one in values)).tobytes()


def spoken_until(name, length):
    """The last seconds of speech before a sentence, without the pauses this script puts in."""
    before = b""
    for one, _, part in voices:
        if one == name:
            return before[-2 * round(length * RATE):]
        before += part


def first_missing(said, found):
    have = set()
    for block in difflib.SequenceMatcher(None, said, found[-(len(said) + 6):], autojunk=False).get_matching_blocks():
        have |= set(range(block.a, block.a + block.size))
    return [word for n, word in enumerate(said) if n not in have]


print("START", MODEL, flush=True)
totals = {}
for name, said, part in voices[8:]:
    for pause in (0.3, 1.0):
        talk = spoken_until(name, 27.8 - pause)
        talk += b"\0\0" * round(pause * RATE)
        piece = (talk + part)[:2 * 30 * RATE]
        heard_until = 30 - len(talk) / 2 / RATE
        inside = said[:max(0, int(len(said) * min(1, heard_until / (len(part) / 2 / RATE)) - 0.7))]
        for factor in (1, 0.2, 0.05, 0.02, 0.008):
            quiet = louder(piece, factor)
            long, short = heard(quiet), heard(quiet[-2 * 10 * RATE:])
            missing, control = first_missing(inside, long), first_missing(inside, short)
            row = totals.setdefault((pause, factor), [0, 0, 0, 0])
            row[0] += 1
            row[1] += len(missing) >= 3 and len(control) < 3
            row[2] += len(missing) >= 3 and len(control) >= 3
            row[3] += len(inside)
            if len(missing) >= 3:
                back = first_missing(inside, heard(louder(quiet, 1 / factor))) if factor < 1 else missing
                print("  LOST", MODEL, name, "pause", pause, "loudness", factor, "|", " ".join(missing), "| the last 10 s alone lack:", " ".join(control) or "nothing", "| made loud again lacks:", " ".join(back) or "nothing", "| ends with:", " ".join(long[-8:]), flush=True)
    if time.time() > began + 1500:
        print("NO TIME after", name, flush=True)
        break
for (pause, factor), (count, lost, both, words) in sorted(totals.items()):
    print("SHORT LAST WINDOW", MODEL, "pause", pause, "s | loudness", factor, "|", lost, "of", count, "sentences lost in the 30 s piece but read from its last 10 s |", both, "lost in both | words looked for", words, flush=True)
name, said, part = voices[12]
talk = spoken_until(name, 24)
piece = (talk + part)[:2 * 30 * RATE]
silent = piece[:len(talk)] + b"\0" * (len(piece) - len(talk))
print("CONTROL", MODEL, "the last sentence taken out on purpose, has to be named:", " ".join(first_missing(said, heard(silent))) or "NOT FOUND, the counting proves nothing", "| with it:", " ".join(first_missing(said, heard(piece))) or "nothing missing", flush=True)
print("DONE", MODEL, "reads", reads, "in", round(time.time() - began), "s", flush=True)
