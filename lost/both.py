"""The published Recall 1.0.3 against the commit that reads the end of a clip again, English model, macOS 26.

Recall itself reads every piece, in fixed pieces of 30 s (`recall transcribe --chunk-seconds 30`), the
same sound for both. All speech is made up. One of three parts:
 anywhere  the call's sentences in four orders, 0.3 or 0.1 s apart, a piece every 0.4 s, in mixed order
 moved     the sentence that 1.0.3 lost, begun 24 to 29.5 s into a piece in steps of 0.05 s, and every
           other sentence the same way in steps of 0.25 s
 endings   sentences with a repeated word near the end, and speech followed by silence, room noise,
           typing, music, a hum or beeps

 LOST      three or more words in a row missing. Words within 0.5 s of a cut aren't counted
 EXTRA     words that only the repaired version has and nobody said, or a word written twice
 CUT       the same, but it's the piece's very last word and the piece's end cuts speech there
 GONE      1.0.3's own words that the repaired version lacks or changes

Limits, written before the first run: GOOD needs no EXTRA and nothing GONE. The lost sentence may be
missing nowhere, and at most a fifth of today's other losses may be left. CUT is listed and left to
the people who decide. If today's version loses nothing, the run says so and shows no gain.
"""

import array
import json
import math
import os
import pathlib
import random
import re
import resource
import struct
import subprocess
import sys
import time

if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
work, programs, part_name = pathlib.Path(sys.argv[1]), {"1.0.3": sys.argv[2], "repaired": sys.argv[3]}, sys.argv[4]
here = pathlib.Path(__file__).resolve().parent
RATE = 16000
PIECE = 30 * RATE
PIECE_AT = 1051111
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12", "seven": "7", "two": "2", "one": "1", "four": "4", "nine": "9"}
began, draw, until = time.time(), random.Random(1226), time.time() + 2500
spent = {name: [0.0, 0.0, 0] for name in programs}


def plain(text):
    words = [SAME.get(word, word) for word in re.sub(r"[^a-z0-9' ]+", " ", text.lower().replace("\u2019", "'")).split()]
    return [part for word in words for part in (word if word.isdigit() else [word])]


def say(voice, text, trim=True):
    file = work / "say.wav"
    subprocess.run(["/usr/bin/say", "-v", voice, "--file-format=WAVE", f"--data-format=LEI16@{RATE}", "-o", file, text],
                   check=True, timeout=120)
    sound = [round(value * 32768) for value in wav(file.name)]
    file.unlink()
    if not trim:
        return [value / 32768 for value in sound]
    loud = [n for n, value in enumerate(sound) if abs(value) > 40]
    return [value / 32768 for value in sound[loud[0]:loud[-1] + 1]]


def wav(name):
    """16-bit samples of a file. The wave module of this Python can't open every header macOS writes."""
    data, at = (work / name).read_bytes(), 12
    while data[at:at + 4] != b"data":
        if data[at:at + 4] == b"fmt " and (data[at + 10:at + 12], data[at + 12:at + 16], data[at + 22:at + 24]) != (b"\1\0", (16000).to_bytes(4, "little"), b"\x10\0"):
            raise SystemExit("STOPPED, not 16 kHz, one channel, 16 bit")
        at += 8 + int.from_bytes(data[at + 4:at + 8], "little") + int.from_bytes(data[at + 4:at + 8], "little") % 2
        if at >= len(data):
            raise SystemExit("STOPPED, no sound in the file")
    size = int.from_bytes(data[at + 4:at + 8], "little")
    return [value / 32768 for value in array.array("h", data[at + 8:at + 8 + size - size % 2])]


def write(pieces):
    file = work / "pieces.wav"
    body = array.array("h", [max(-32768, min(32767, round(value * 32768))) for piece in pieces for value in piece]).tobytes()
    file.write_bytes(b"RIFF" + struct.pack("<I", 36 + len(body)) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, RATE, 2 * RATE, 2, 16)
                     + b"data" + struct.pack("<I", len(body)) + body)
    return file


LINE = re.compile(r"^\[(\d+):(\d+):(\d+\.\d) - (\d+):(\d+):(\d+\.\d)\] [^:]*: (.*)$")


def run(name, file, many):
    """What one version of Recall hears in each piece."""
    before, start = resource.getrusage(resource.RUSAGE_CHILDREN), time.time()
    done = subprocess.run([programs[name], "transcribe", str(file), "--chunk-seconds", "30", "--no-speakers", "--no-relabel", "--no-multilingual"],
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=1200)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    if done.returncode:
        raise SystemExit(f"STOPPED, {name} didn't read: " + (done.stdout + done.stderr)[-300:])
    spent[name][0] += time.time() - start
    spent[name][1] += after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
    spent[name][2] += many
    heard = [[] for _ in range(many)]
    for line in done.stdout.splitlines():
        found = LINE.match(line)
        if found:
            a, b, c, d, e, f = (float(one) for one in found.groups()[:6])
            heard[min(many - 1, int(((a * 3600 + b * 60 + c) + (d * 3600 + e * 60 + f)) / 2 // 30))] += plain(found.group(7))
        elif line.strip() and line.strip() != "No speech found.":
            raise SystemExit("STOPPED, a line this script can't read: " + line[:200])
    return heard


def read(items, size=40):
    """Each item with what both versions hear in it. Items begin with a function that gives the sound."""
    for first in range(0, len(items), size):
        if first and time.time() > until:
            print(f"OUT OF TIME after {first} of {len(items)} pieces", flush=True)
            return
        some = items[first:first + size]
        sounds = [one[0]() for one in some]
        if any(len(sound) != PIECE for sound in sounds):
            raise SystemExit("STOPPED, a piece isn't 30 s long")
        file = write(sounds)
        names = list(programs) if first // size % 2 else list(programs)[::-1]
        heard = {name: run(name, file, len(some)) for name in names}
        for n, one in enumerate(some):
            yield one, heard["1.0.3"][n], heard["repaired"][n]


def beyond(said, heard):
    """Heard words that weren't said, or came out wrong, and said words that are missing. What was heard before them is ignored."""
    rows = [[0] * (len(heard) + 1)]
    for at, word in enumerate(said, 1):
        row = [at]
        for place, other in enumerate(heard, 1):
            row.append(min(rows[-1][place - 1] + (word != other), rows[-1][place] + 1, row[-1] + 1))
        rows.append(row)
    more, gone, at, place = [], [], len(said), len(heard)
    while at:
        now = rows[at][place]
        if place and now == rows[at - 1][place - 1] + (said[at - 1] != heard[place - 1]):
            at, place = at - 1, place - 1
            more += [heard[place]] if said[at] != heard[place] else []
        elif place and now == rows[at][place - 1] + 1:
            place -= 1
            more.append(heard[place])
        else:
            at -= 1
            gone.append(said[at])
    return more[::-1], gone[::-1]


def missing(said, heard, context=()):
    """The longest row of missing words, and all of them. The words said before them only help to find the place."""
    said, skip = list(context) + said, len(context)
    rows = [[0] * (len(heard) + 1)]
    for at, word in enumerate(said, 1):
        row = [at]
        for place, other in enumerate(heard, 1):
            row.append(min(rows[-1][place - 1] + (word != other), rows[-1][place] + 1, row[-1] + 1))
        rows.append(row)
    states, at = [False] * len(said), len(said)
    place = min(range(len(heard) + 1), key=lambda one: (rows[-1][one], -one))
    while at:
        now = rows[at][place]
        if now == rows[at - 1][place] + 1:
            at -= 1
            states[at] = True
        elif place and now == rows[at - 1][place - 1] + (said[at - 1] != heard[place - 1]):
            at, place = at - 1, place - 1
        else:
            place -= 1
    said, states = said[skip:], states[skip:]
    most = run_ = 0
    for one in states:
        run_ = run_ + 1 if one else 0
        most = max(most, run_)
    return most, [word for word, one in zip(said, states) if one]


def show(words):
    return " ".join(words) or "nothing"


total = {"pieces": 0, "extra": 0, "cut": 0, "gone": 0, "changed": 0, "not said today": 0}


def judge(label, said, old, new, ends_in_speech):
    """Adds up the words only the repaired version has and nobody said, and 1.0.3's words that it lacks."""
    total["pieces"] += 1
    total["changed"] += old != new
    now, then = beyond(said, old)[0], beyond(said, new)[0]
    total["not said today"] += len(now)
    if new[:len(old)] != old:
        total["gone"] += 1
        print(f"  GONE {label} | 1.0.3: {show(old[-12:])} | repaired: {show(new[-12:])}", flush=True)
    if old == new:
        return
    for word in now:
        if word in then:
            then.remove(word)
    if then:
        kind = "cut" if ends_in_speech and then == [new[-1]] else "extra"
        total[kind] += 1
        print(f"  {kind.upper()} {label} | nobody said: {show(then)} | 1.0.3 ends with: {show(old[-6:])} | repaired adds: {show(new[len(old):])} | "
              f"said last: {show(said[-6:])}", flush=True)


for wanted, said, heard in (([], "a b no no c", "x a b no no c"), (["no"], "a b no no c", "a b no no no c"), (["yeah"], "a b no no c", "a b no no c yeah")):
    if beyond(said.split(), heard.split())[0] != wanted:
        raise SystemExit("STOPPED, this script counts extra words wrongly")
if missing("a b c d e".split(), "z a b".split()) != (3, ["c", "d", "e"]) or missing("b c".split(), "a b c d".split())[0]:
    raise SystemExit("STOPPED, this script counts missing words wrongly")
if missing("two goats slept".split(), "my dog went to the river".split(), "to the river".split()) != (3, ["two", "goats", "slept"]):
    raise SystemExit("STOPPED, this script doesn't see a missing sentence")
for heard, wanted in (("goes out tonight and forget the pillow my brother takes it to the river", 11),
                      ("pillow my brother takes it to the river 2 goats slept in the garden while the farmer fixed the", 0),
                      ("pillow my brother takes it to the river goats slept in the garden while the farmer fixed the", 1)):
    if len(missing(plain("two goats slept in the garden while the farmer fixed the"), plain(heard), plain("my brother takes it to the river"))[1]) != wanted:
        raise SystemExit("STOPPED, this script misreads the known piece")
if plain("Four four nine, 10") != plain("449 ten"):
    raise SystemExit("STOPPED, numbers are compared wrongly")

print("START", part_name, flush=True)
call = wav("call.wav")
LOST = plain("two goats slept in the garden while the farmer fixed the")
clip = wav("clip.wav")
known = [("the piece", wav("mac.wav")), ("the saved clip", clip), ("a calm piece", call[PIECE_AT - 60 * RATE:PIECE_AT - 30 * RATE])]
back = True
for (sound, name), old, new in read([(lambda one=one: (one + [0.0] * PIECE)[:PIECE], name) for name, one in known]):
    a, b = (missing(LOST, heard, plain("my brother takes it to the river"))[1] for heard in (old, new))
    if name != "a calm piece":
        back = back and len(a) >= 3 and len(b) <= 1
        print(f"PIECE {name} | 1.0.3 lacks {len(a)} of 11 words | repaired lacks: {show(b)}", flush=True)
    else:
        print(f"PIECE {name} | both the same: {old == new}", flush=True)
spoken = json.loads((here / "spoken.json").read_text())["call"]


def quiet(seconds):
    return [draw.uniform(-1, 1) * 0.0001 for _ in range(round(seconds * RATE))]


def loud_part(sound):
    loud = [n for n, value in enumerate(sound) if abs(value) > 0.002]
    return loud[0], loud[-1]


def stream(order, pause):
    """Sentences one after the other, with the time of the middle of each word, about."""
    sound, words = [], []
    for number in order:
        own, one = parts[number]
        a, b = loud_part(one)
        words += [((len(sound) + a + (b - a) * (n + 0.5) / len(own)) / RATE, word) for n, word in enumerate(own)]
        sound = sound + one + [0.0] * round(pause * RATE)
    return sound, words


def around(words, start):
    """Words clearly inside a piece, and all that can be heard in it."""
    return [word for at, word in words if start + 0.5 <= at <= start + 29.5], [word for at, word in words if start - 0.3 <= at <= start + 30.3]


losses = {}


def count(group, label, said, old, new, context=()):
    a, b = missing(said, old, context), missing(said, new, context)
    row = losses.setdefault(group, [0, 0, 0, 0, 0, 0])
    for n, value in enumerate((1, len(said), a[0] >= 3, b[0] >= 3, len(a[1]), len(b[1]))):
        row[n] += value
    if a[0] >= 3 or b[0] >= 3:
        print(f"  LOST {label} | 1.0.3 lacks: {show(a[1])} | repaired lacks: {show(b[1])}", flush=True)


if part_name in ("anywhere", "moved"):
    parts = [(plain(one["text"]), say(one["voice"], one["text"], trim=False)) for one in spoken]
if part_name == "anywhere":
    orders = [list(range(len(parts)))]
    for _ in range(3):
        orders.append(draw.sample(orders[0], len(parts)))
    streams = [stream(order, pause) for order, pause in zip(orders, (0.3, 0.1, 0.3, 0.1))]
    places = [(n, start) for n, (sound, _) in enumerate(streams) for start in range(0, len(sound) - PIECE, 2 * RATE // 5)]
    draw.shuffle(places)
    for (_, n, start), old, new in read([(lambda n=n, start=start: streams[n][0][start:start + PIECE], n, start) for n, start in places]):
        inside, near = around(streams[n][1], start / RATE)
        label = f"order {n} from {start / RATE:.1f} s"
        count("ANYWHERE", label, inside, old, new)
        judge(label, near, old, new, True)

if part_name == "moved":
    number = next(n for n, one in enumerate(spoken) if one["id"] == "long-08")
    line, words = stream(range(len(parts)), 0.3)
    starts, at = [], 0
    for own, one in parts:
        starts.append(at + loud_part(one)[0])
        at += len(one) + round(0.3 * RATE)
    first = PIECE_AT + round(27.21 * RATE)
    a, b = loud_part(parts[number][1])
    tail = [(first / RATE + (b - a) * (n + 0.5) / len(parts[number][0]) / RATE, word) for n, word in enumerate(parts[number][0])]
    tail = [(0, word) for word in parts[number - 1][0][-8:]] + tail
    items = [(lambda turn=turn: call[first - round((24 + turn * 0.05) * RATE):][:PIECE], "THE LOST SENTENCE", None, 24 + turn * 0.05) for turn in range(111)]
    others = [(n, 24 + turn * 0.25) for n in range(len(parts)) if starts[n] > 29.6 * RATE and starts[n] + 7 * RATE < len(line) for turn in range(23)]
    draw.shuffle(others)
    items += [(lambda n=n, at=at: line[starts[n] - round(at * RATE):][:PIECE], "OTHER SENTENCES", n, at) for n, at in others]
    for (_, group, n, at), old, new in read(items):
        if n is None:
            begin, own = first / RATE - at, tail
            inside = [word for when, word in own[8:] if when <= begin + 29.5]
            context, near = parts[number - 1][0][-8:], [word for one in parts[number - 1:number + 3] for word in one[0]]
            label = f"the lost sentence at {at:.2f} s"
        else:
            begin = starts[n] / RATE - at
            low, high = starts[n] / RATE, (starts[n] + loud_part(parts[n][1])[1] - loud_part(parts[n][1])[0]) / RATE
            inside = [word for when, word in words if low <= when <= min(high, begin + 29.5)]
            context, near = parts[n - 1][0][-8:], around(words, begin)[1]
            label = f"{spoken[n]['id']} at {at:.2f} s"
        judge(label, near, old, new, True)
        if len(inside) >= 3:
            count(group + (f" that begin in second {int(at)}" if n is not None else ""), label, inside, old, new, context)

if part_name == "endings":
    before = [(plain(one["text"]), say(one["voice"], one["text"])) for one in spoken if one["voice"] == "Karen"][1:8]
    REPEATED = ["No, no, thanks.", "No, no, no, that is fine.", "Yes, yes, we can go.", "We counted four four nine nine two.",
                "It was very, very cold.", "Wait, wait, I see it now.", "Bye, bye, see you soon.", "That that he said was right."]

    def talk(length):
        """Whole sentences that end exactly at this moment, and their words. The first one may be cut."""
        sound, words, n = [], [], draw.randrange(len(before))
        while len(sound) < length * RATE:
            own, part = before[n % len(before)]
            sound, words, n = part + quiet(0.3) + sound, own + words, n + 1
        sound = sound[:-round(0.3 * RATE)]
        sound = quiet(length - len(sound) / RATE) + sound if len(sound) < length * RATE else sound
        return sound[len(sound) - round(length * RATE):], words

    items = []
    for one in REPEATED:
        own, sound = plain(one), say("Karen", one)
        for turn in range(21):
            for pause in (0.3, 0.05):
                at = 24 + turn * 0.25
                lead, said = talk(at - pause)
                whole = (lead + quiet(pause) + sound + quiet(6))[:PIECE]
                over = at + len(sound) / RATE > 30
                inside = own if not over else own[:max(0, math.ceil(len(own) * (30 - at) * RATE / len(sound)))]
                items.append((lambda whole=array.array("f", whole): list(whole), "REPEATED WORDS", f"'{one}' at {at:.2f} s, pause {pause}", said + inside, over, inside))
    six = 6 * RATE
    typing = quiet(6)
    for start in range(2000, six - 800, 3700):
        for n in range(400):
            typing[start + n] += draw.uniform(-0.3, 0.3) * math.exp(-n / 60)
    chords = [(262, 330, 392), (220, 262, 330), (294, 349, 440), (196, 247, 294)]
    ends = {"silence": [0.0] * six, "room noise": [draw.gauss(0, 0.02) for _ in range(six)], "typing": typing,
            "music": [sum(math.sin(2 * math.pi * tone * n / RATE) for tone in chords[n * 4 // six]) * 0.1 for n in range(six)],
            "hum": [0.1 * math.sin(2 * math.pi * 120 * n / RATE) for n in range(six)],
            "beeps": [0.2 * math.sin(2 * math.pi * 880 * n / RATE) if n % RATE < 3000 else 0.0 for n in range(six)]}

    for name, end in ends.items():
        for loud in (1, 0.3, 0.1):
            for place in (23.6, 24, 24.4, 24.8, 25.2, 25.6, 26, 26.4, 26.8, 27.2):
                lead, said = talk(place)
                whole = (lead + quiet(0.2) + [value * loud for value in end] + quiet(1))[:PIECE]
                items.append((lambda whole=array.array("f", whole): list(whole), f"ENDING {name}", f"{name} x{loud}, speech ends at {place} s", said, False, []))
    draw.shuffle(items)
    for (_, group, label, said, over, inside), old, new in read(items):
        judge(label, said, old, new, over)
        count(group, label, said[-25:] if not over else (said[:-1] or said)[-25:], old, new)

for group, row in sorted(losses.items()):
    print(f"{group} | pieces {row[0]}, words {row[1]} | three or more words in a row missing: 1.0.3 {row[2]}, repaired {row[3]} | all missing words: 1.0.3 {row[4]}, repaired {row[5]}", flush=True)
print(f"WORDS {part_name} | pieces {total['pieces']} | read differently {total['changed']} | EXTRA in {total['extra']} | CUT in {total['cut']} | GONE in {total['gone']} | "
      f"for scale, words nobody said in 1.0.3's own text {total['not said today']}", flush=True)
for name, (took, processor, many) in spent.items():
    print(f"COST {name} | {many} pieces of 30 s, {took:.0f} s, {processor:.0f} s of processor, program start and model load included | {processor / max(1, many) * 120:.0f} s of processor for an hour of nonstop speech. Power isn't measured", flush=True)
own = [row for group, row in losses.items() if group == "THE LOST SENTENCE"]
rest = [row for group, row in losses.items() if group != "THE LOST SENTENCE"]
today, left = sum(row[2] for row in rest), sum(row[3] for row in rest)
good = back and not total["extra"] and not total["gone"] and not any(row[3] for row in own) and left <= today / 5
print(f"RESULT {part_name}: {'GOOD' if good else 'NOT GOOD'} | the piece came back {back} | other losses {today} today, {left} left"
      f"{'' if today or any(row[2] for row in own) else ' (1.0.3 lost nothing here, so no gain is shown)'} | EXTRA {total['extra']} | GONE {total['gone']} | CUT {total['cut']}", flush=True)
print("DONE", part_name, "in", round(time.time() - began), "s", flush=True)
