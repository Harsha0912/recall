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
 CUT       the same, but it's the piece's very last word, and by the spoken times a word began before
           the piece's end and ended after it. Within 0.08 s of the word's edge it stays EXTRA
 AT A CUT  what each version writes for a word that the piece's end cuts in half: the right word,
           nothing, or a wrong one. For the repaired version also only where it added words
 GONE      1.0.3's own words that the repaired version lacks or changes

Limits, written before the first run: GOOD needs no EXTRA and nothing GONE. The lost sentence may be
missing nowhere, and at most a fifth of today's other losses may be left. CUT is listed and left to
the people who decide, beside how often 1.0.3 itself writes a wrong word at a cut. The spoken times
come from the multilingual model, which reads every sentence by itself. A word lasts until the next begins.

Limits for such cut words, set by the people who decide before any English result of this kind:
 LIMIT 1   of all clips, the share with a wrong word at the cut is at most 1 point higher with the
           repair than with 1.0.3. The lost sentence, moved on purpose, is counted by itself
 LIMIT 2   for every new wrong word at a cut, at least five right words that 1.0.3 lacks come back
Both are for the three parts together, so this prints the counts too. If today's version loses nothing, the run says so and shows no gain.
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
reader = sys.argv[5]
here = pathlib.Path(__file__).resolve().parent
RATE = 16000
PIECE = 30 * RATE
PIECE_AT = 1051111
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12", "seven": "7", "two": "2", "one": "1", "four": "4", "nine": "9"}
began, draw, until = time.time(), random.Random(1226), time.time() + 2350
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


EDGE = 0.08
TURNS = {"no", "not", "never", "nothing", "nobody", "none", "without", "three", "five", "six", "eight", "hundred", "thousand"}
shares = {}
cuts = {name: {"right": 0, "nothing": 0, "wrong": 0, "unclear": 0} for name in ("1.0.3", "repaired", "repaired where it added words")}


def at_a_cut(said, heard):
    """What was written for the last said word, which the piece's end cuts. Only clear if the two words before it are there."""
    if len(said) < 3 or len(heard) < 3 or said[-1] == said[-2]:
        return "unclear"
    if heard[-2:] == said[-3:-1]:
        return "nothing"
    if heard[-3:-1] == said[-3:-1]:
        return "right" if heard[-1] == said[-1] else "wrong"
    return "unclear"


def matched(said, heard):
    """How many said words are there and right, in their order."""
    rows = [[0] * (len(heard) + 1)]
    for word in said:
        row = [0]
        for place, other in enumerate(heard, 1):
            row.append(max(rows[-1][place - 1] + (word == other), rows[-1][place], row[-1]))
        rows.append(row)
    return rows[-1][-1]


def judge(group, label, said, old, new, cut=None):
    """Adds up the words only the repaired version has and nobody said, and 1.0.3's words that it lacks."""
    total["pieces"] += 1
    row = shares.setdefault("THE LOST SENTENCE" if group == "THE LOST SENTENCE" else "ALL OTHER CLIPS", {"clips": 0, "wrong in 1.0.3": 0, "wrong in repaired": 0, "new wrong": 0, "right words back": 0})
    clear_cut = bool(cut and cut[0] > EDGE and cut[1] > EDGE)
    wrong = [clear_cut and at_a_cut(said, heard) == "wrong" for heard in (old, new)]
    row["clips"] += 1
    row["wrong in 1.0.3"] += wrong[0]
    row["wrong in repaired"] += wrong[1]
    row["right words back"] += max(0, matched(said, new) - matched(said, old))
    total["changed"] += old != new
    if cut and cut[0] > EDGE and cut[1] > EDGE:
        for name, heard, counts in (("1.0.3", old, True), ("repaired", new, True), ("repaired where it added words", new, old != new)):
            what = at_a_cut(said, heard)
            if counts:
                cuts[name][what] += 1
            if counts and what == "wrong" and name != "repaired":
                print(f"  AT A CUT {name} | {label} | said {said[-1]}, {cut[0]:.2f} s of it in the piece, {cut[1]:.2f} s after it | wrote {heard[-1]}", flush=True)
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
        kind = "cut" if cut and cut[0] > EDGE and cut[1] > EDGE and then == [new[-1]] and at_a_cut(said, new) == "wrong" else "extra"
        total[kind] += 1
        row["new wrong"] += kind == "cut"
        mark = [word for word in said[-1:] + then if word.isdigit() or word in TURNS or word.endswith("n't")]
        print(f"  {kind.upper()} {label} | nobody said: {show(then)} | 1.0.3 ends with: {show(old[-6:])} | repaired adds: {show(new[len(old):])} | "
              f"said last: {show(said[-6:])}" + (f" | the last one is {cut[0]:.2f} s in the piece and {cut[1]:.2f} s after it" if cut else "") + (f" | LOOK, a no or a number: {show(mark)}" if mark else ""), flush=True)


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

if [at_a_cut("farmer fixed the fence".split(), one.split()) for one in ("farmer fixed the feet", "farmer fixed the", "farmer fixed the fence", "to the river", "feet")] != ["wrong", "nothing", "right", "unclear", "unclear"]:
    raise SystemExit("STOPPED, this script reads the last word wrongly")


def times(sentences):
    """When each word of a sentence begins and ends, in seconds from the start of its sound."""
    paths = []
    for n, (_, sound) in enumerate(sentences):
        file = work / f"sentence-{n}.raw"
        file.write_bytes(array.array("f", [0.0] * (RATE // 2) + list(sound) + [0.0] * RATE).tobytes())
        paths.append(str(file))
    done = subprocess.run([reader, "multilingual"], input="\n".join(paths) + "\n", capture_output=True, text=True, timeout=900)
    heard = [json.loads(line[line.index("HEARD {") + 6:])["words"] for line in done.stdout.splitlines() if "HEARD {" in line]
    if done.returncode or len(heard) != len(sentences):
        raise SystemExit("STOPPED, no spoken times: " + done.stderr[-300:])
    found, right, every = [], 0, 0
    for (own, sound), words in zip(sentences, heard):
        flat = [(one["start"] - 0.5, word) for one in words for word in plain(one["text"])]
        a, b = (value / RATE for value in loud_part(sound))
        rows = [list(range(len(flat) + 1))]
        for at, word in enumerate(own, 1):
            row = [at]
            for place, (_, other) in enumerate(flat, 1):
                row.append(min(rows[-1][place - 1] + (word != other), rows[-1][place] + 1, row[-1] + 1))
            rows.append(row)
        starts, at, place = [None] * len(own), len(own), len(flat)
        while at and place:
            if rows[at][place] == rows[at - 1][place - 1] + (own[at - 1] != flat[place - 1][1]):
                at, place = at - 1, place - 1
                if own[at] == flat[place][1]:
                    starts[at] = max(a, flat[place][0])
            elif rows[at][place] == rows[at - 1][place] + 1:
                at -= 1
            else:
                place -= 1
        right, every = right + sum(one is not None for one in starts), every + len(own)
        starts[0] = a
        rows = []
        for n, word in enumerate(own):
            later = next((one for one in starts[n + 1:] if one is not None and (starts[n] is None or one > starts[n])), b)
            earlier = next(one for one in starts[n::-1] if one is not None)
            sure = starts[n] is not None and (n + 1 == len(own) or starts[n + 1] is not None)
            rows.append((earlier, max(earlier, later), word, sure))
        found.append(rows)
    print(f"TIMES for {right} of {every} words, the others count as not sure", flush=True)
    if right < 0.9 * every:
        raise SystemExit("STOPPED, too few spoken times")
    return found


def spoken_until(words, end):
    """Words begun before a moment, and how much of the last one lies before and after it, if it's cut."""
    begun = [one for one in words if one[0] < end]
    last = begun[-1] if begun else None
    return [one[2] for one in begun], (end - last[0], last[1] - end) if last and last[3] and last[1] > end else None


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
    """Sentences one after the other, with the times of each word."""
    sound, words = [], []
    for number in order:
        own, one = parts[number]
        words += [(len(sound) / RATE + a, len(sound) / RATE + b, word, sure) for a, b, word, sure in when_said[number]]
        sound = sound + one + [0.0] * round(pause * RATE)
    return sound, words


def around(words, start):
    """Words clearly inside a piece, all that began in it, and the cut one at its end."""
    said, cut = spoken_until([one for one in words if one[1] > start], start + 30)
    return [word for a, b, word, _ in words if start + 0.5 <= a and b <= start + 29.6], said, cut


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
    when_said = times(parts)
if part_name == "anywhere":
    orders = [list(range(len(parts)))]
    for _ in range(3):
        orders.append(draw.sample(orders[0], len(parts)))
    streams = [stream(order, pause) for order, pause in zip(orders, (0.3, 0.1, 0.3, 0.1))]
    places = [(n, start) for n, (sound, _) in enumerate(streams) for start in range(0, len(sound) - PIECE, 2 * RATE // 5)]
    draw.shuffle(places)
    for (_, n, start), old, new in read([(lambda n=n, start=start: streams[n][0][start:start + PIECE], n, start) for n, start in places]):
        inside, near, cut = around(streams[n][1], start / RATE)
        label = f"order {n} from {start / RATE:.1f} s"
        count("ANYWHERE", label, inside, old, new)
        judge("ANYWHERE", label, near, old, new, cut)

if part_name == "moved":
    number = next(n for n, one in enumerate(spoken) if one["id"] == "long-08")
    line, words = stream(range(len(parts)), 0.3)
    starts, at = [], 0
    for own, one in parts:
        starts.append(at + loud_part(one)[0])
        at += len(one) + round(0.3 * RATE)
    first = PIECE_AT + round(27.21 * RATE)
    lost_sound = call[first - RATE // 5:first + round((when_said[number][-1][1] - when_said[number][0][0] + 0.15) * RATE)]
    tail = [(first / RATE - 0.2 + a, first / RATE - 0.2 + b, word, sure) for a, b, word, sure in times([(parts[number][0], lost_sound)])[0]]
    after = [(tail[-1][1] + 0.2 + a - when_said[number + 1][0][0], tail[-1][1] + 0.2 + b - when_said[number + 1][0][0], word, False) for a, b, word, _ in when_said[number + 1]]
    items = [(lambda turn=turn: call[first - round((24 + turn * 0.05) * RATE):][:PIECE], "THE LOST SENTENCE", None, 24 + turn * 0.05) for turn in range(111)]
    others = [(n, 24 + turn * 0.25) for n in range(len(parts)) if starts[n] > 29.6 * RATE and starts[n] + 7 * RATE < len(line) for turn in range(23)]
    draw.shuffle(others)
    items += [(lambda n=n, at=at: line[starts[n] - round(at * RATE):][:PIECE], "OTHER SENTENCES", n, at) for n, at in others]
    for (_, group, n, at), old, new in read(items):
        if n is None:
            begin = first / RATE - at
            inside = [word for a, b, word, _ in tail if b <= begin + 29.6]
            said, cut = spoken_until(tail + after, begin + 30)
            context, near = parts[number - 1][0][-8:], parts[number - 1][0] + said
            label = f"the lost sentence at {at:.2f} s"
        else:
            begin = starts[n] / RATE - at
            low, high = starts[n] / RATE, when_said[n][-1][1] + (starts[n] - loud_part(parts[n][1])[0]) / RATE
            inside = [word for a, b, word, _ in words if low - 0.01 <= a <= high and b <= min(high + 0.01, begin + 29.6)]
            _, near, cut = around(words, begin)
            context = parts[n - 1][0][-8:]
            label = f"{spoken[n]['id']} at {at:.2f} s"
        judge(group, label, near, old, new, cut)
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
    said_twice = [(plain(one), say("Karen", one)) for one in REPEATED]
    for one, (own, sound), when in zip(REPEATED, said_twice, times(said_twice)):
        for turn in range(21):
            for pause in (0.3, 0.05):
                at = 24 + turn * 0.25
                lead, said = talk(at - pause)
                whole = (lead + quiet(pause) + sound + quiet(6))[:PIECE]
                inside, cut = spoken_until(when, 30 - at)
                items.append((lambda whole=array.array("f", whole): list(whole), "REPEATED WORDS", f"'{one}' at {at:.2f} s, pause {pause}", said + inside, cut, inside))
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
                items.append((lambda whole=array.array("f", whole): list(whole), f"ENDING {name}", f"{name} x{loud}, speech ends at {place} s", said, None, []))
    kite = wav("kite.wav")
    said_there = plain("are still on it a yellow kite was stuck in the old tree behind the school I will call the tiger garden about the violin evening before Tuesday")
    tries = {"1.0.3": [], "repaired": []}
    for (_, begin), old, new in read([(lambda begin=begin: kite[round(begin * RATE):][:PIECE], begin) for begin in [26.5 + n * 0.5 for n in range(44)]]):
        for name, heard in (("1.0.3", old), ("repaired", new)):
            inside = said_there if begin + 30 >= 55.6 else None
            if inside:
                row, gone = missing(said_there[4:], heard, said_there[:4])
                tries[name].append(row)
                if row >= 3:
                    print(f"  KITE {name} | piece from {begin:.1f} s | lacks: {show(gone)}", flush=True)
    for name, rows in tries.items():
        print(f"KITE {name} | another call's whole sound, 48 to 55.5 s in it | pieces {len(rows)} | three or more words in a row missing in {sum(one >= 3 for one in rows)}", flush=True)
    draw.shuffle(items)
    for (_, group, label, said, cut, inside), old, new in read(items):
        judge(group, label, said, old, new, cut)
        count(group, label, said[-25:] if not cut else said[-26:-1], old, new)

for group, row in sorted(losses.items()):
    print(f"{group} | pieces {row[0]}, words {row[1]} | three or more words in a row missing: 1.0.3 {row[2]}, repaired {row[3]} | all missing words: 1.0.3 {row[4]}, repaired {row[5]}", flush=True)
print(f"WORDS {part_name} | pieces {total['pieces']} | read differently {total['changed']} | EXTRA in {total['extra']} | CUT in {total['cut']} | GONE in {total['gone']} | "
      f"for scale, words nobody said in 1.0.3's own text {total['not said today']}", flush=True)
for name, row in cuts.items():
    clear = row["right"] + row["nothing"] + row["wrong"]
    print(f"AT A CUT {name} | cut words {clear}, not clear {row['unclear']} | right {row['right']}, left out {row['nothing']}, wrong {row['wrong']} | "
          f"wrong in 100 cut words: {100 * row['wrong'] / clear if clear else 0:.1f}", flush=True)
for group, row in shares.items():
    now, then = (100 * row[key] / row["clips"] for key in ("wrong in 1.0.3", "wrong in repaired"))
    enough = row["right words back"] >= 5 * row["new wrong"]
    print(f"LIMITS {part_name}, {group} | " + ", ".join(f"{key} {value}" for key, value in row.items()), flush=True)
    print(f"  LIMIT 1: {now:.2f}% of the clips with 1.0.3, {then:.2f}% with the repair, {then - now:+.2f} points, {'holds' if then - now <= 1 else 'MISSED'} | "
          f"LIMIT 2: {row['right words back']} right words back for {row['new wrong']} new wrong ones, {'holds' if enough else 'MISSED'}", flush=True)
for name, (took, processor, many) in spent.items():
    print(f"COST {name} | {many} pieces of 30 s, {took:.0f} s, {processor:.0f} s of processor, program start and model load included | {processor / max(1, many) * 120:.0f} s of processor for an hour of nonstop speech. Power isn't measured", flush=True)
own = [row for group, row in losses.items() if group == "THE LOST SENTENCE"]
rest = [row for group, row in losses.items() if group != "THE LOST SENTENCE"]
today, left = sum(row[2] for row in rest), sum(row[3] for row in rest)
good = back and not total["extra"] and not total["gone"] and not any(row[3] for row in own) and left <= today / 5
print(f"RESULT {part_name}: {'GOOD' if good else 'NOT GOOD'} | the piece came back {back} | other losses {today} today, {left} left"
      f"{'' if today or any(row[2] for row in own) else ' (1.0.3 lost nothing here, so no gain is shown)'} | EXTRA {total['extra']} | GONE {total['gone']} | CUT {total['cut']}", flush=True)
print("DONE", part_name, "in", round(time.time() - began), "s", flush=True)
