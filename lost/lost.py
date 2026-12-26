"""How often does Recall leave out a sentence near the end of a 30 s piece, and does a second read of
the piece's last 14.8 s bring it back?

Found in a made-up browser call on macOS 26 with the published 1.0.3: a sentence that begins 27.2 s
into a piece is in the saved sound and missing in the text. The run before this one compared two
repairs on it. This one adds:
 FIVE TIMES       the same piece five times each way
 LOST SENTENCE    in the call's own sound, beginning 24 to 29.5 s into the piece, in steps of 0.05 s
 OTHER SENTENCES  every other sentence of the call the same way, in steps of 0.25 s, 0.3 s apart
 COST             how many of up to 300 mixed pieces are read again, and the time and processor time
                  on this Mac. It has no speech chip, so power can't be seen here
"Lost" is three or more words in a row. Words in the piece's last 0.4 s aren't counted, nor
places with fewer than three words before that.

Limits, written before the first run: the second read is GOOD if the piece has at least ten of the
eleven words each time, if no place of the LOST SENTENCE loses it any more, and if at most a fifth of
the losses among the OTHER SENTENCES are left. How often it happens today has no limit, it's a number.
"""

import array
import json
import math
import os
import pathlib
import random
import re
import subprocess
import sys
import time

if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
work, reader, model = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
here = pathlib.Path(__file__).resolve().parent
RATE, FRAME = 16000, 480
LOST = "two goats slept in the garden while the farmer fixed the"
PIECE_AT = 1051111
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12", "seven": "7", "two": "2", "one": "1"}
began, count = time.time(), 0
draw = random.Random(1226)
heard_windows, spent = [], {"first": [], "again": []}


def plain(text):
    return [SAME.get(word, word) for word in re.sub(r"[^a-z0-9' ]+", " ", text.lower().replace("\u2019", "'")).split()]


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


engine = subprocess.Popen([reader, model], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
for line in engine.stdout:
    if line.strip().endswith("READY"):
        break
else:
    raise SystemExit("STOPPED, the model didn't load")


def hear(sound):
    global count, heard_windows
    count += 1
    file = work / "piece.raw"
    file.write_bytes(array.array("f", sound).tobytes())
    engine.stdin.write(f"{file}\n")
    engine.stdin.flush()
    for line in engine.stdout:
        if "HEARD {" in line:
            found = json.loads(line[line.index("HEARD {") + 6:])
            heard_windows = found["windows"]
            spent["first" if len(sound) > 28 * RATE else "again"].append((found["milliseconds"], found["processor"]))
            return found["words"]
    raise SystemExit("STOPPED, the reader ended")


def level(part):
    return 20 * math.log10(max(1e-6, math.sqrt(sum(one * one for one in part) / max(1, len(part)))))


def loud_frames(sound):
    """Recall's own rule for sound: above -55 dB and 10 dB above the quietest recent level."""
    floor, found = None, []
    for start in range(0, len(sound), FRAME):
        now = level(sound[start:start + FRAME])
        base = now if floor is None else floor
        floor = min(now, base + 0.1)
        found.append(now > -55 and now > base + 10)
    return found


bar = {"added": [], "refused": [], "only with marks": []}


def without_marks(one):
    """How sure the model is of each token of a word that isn't only punctuation."""
    return [value for value, mark in zip(one["tokens"], one["marks"]) if not mark]


def middle_of(values):
    return f"{sum(values) / len(values):.2f}" if values else "none"


def second_read(words, sound):
    """Recall's repair, the same rule: the latest match, at least two tokens, 0.7 sure on average. Returns the words it adds, or None if it doesn't read again."""
    if len(sound) <= 15 * RATE or not words:
        return None
    frames, last = loud_frames(sound), words[-1]

    def seconds(start, end):
        return 0.03 * sum(frames[max(0, math.ceil(start / 0.03)):max(0, math.ceil(end / 0.03))])

    if seconds(last["end"] + 0.3, len(sound) / RATE) < 0.15:
        return None
    end = sound[-int(14.8 * RATE):]
    offset = (len(sound) - len(end)) / RATE
    again = [{**one, "start": one["start"] + offset, "end": one["end"] + offset} for one in hear(end)]
    if last["end"] > offset:
        same = [n for n, one in enumerate(again)
                if abs(one["start"] - last["start"]) <= 0.5 and plain(one["text"]) == plain(last["text"])]
        if not same:
            return []
        again = again[same[-1] + 1:]
    found = [one for one in again if one["start"] >= last["end"] and seconds(one["start"], one["end"] + 0.3) > 0]
    tokens = [value for one in found for value in one["tokens"]]
    if not found:
        return []
    sure, good = sum(tokens) / len(tokens), len(tokens) >= 2 and sum(tokens) / len(tokens) >= 0.7
    bar["added" if good else "refused"].append(round(sure, 2))
    own = [value for one in found for value in without_marks(one)]
    if good and (len(own) < 2 or sum(own) / len(own) < 0.7):
        bar["only with marks"].append(" ".join(one["text"] for one in found))
    print(f"  {'ADDS' if good else 'REFUSES'} tokens {len(tokens)} sure {sure:.2f}, without marks {len(own)} sure {middle_of(own)} |",
          " ".join(f"{one['text']} ({one['sure']:.2f}, {middle_of(without_marks(one))})" for one in found), flush=True)
    return found if good else []


def compare(spoken, heard):
    """How each spoken word came out, and which heard words were never said."""
    rows = [list(range(len(heard) + 1))]
    for at, word in enumerate(spoken, 1):
        row = [at]
        for place, other in enumerate(heard, 1):
            row.append(min(rows[-1][place - 1] + (word != other), rows[-1][place] + 1, row[-1] + 1))
        rows.append(row)
    states, more = [""] * len(spoken), []
    at, place = len(spoken), len(heard)
    while at or place:
        here_ = rows[at][place]
        if at and place and here_ == rows[at - 1][place - 1] + (spoken[at - 1] != heard[place - 1]):
            at, place = at - 1, place - 1
            states[at] = "right" if spoken[at] == heard[place] else "wrong"
        elif at and here_ == rows[at - 1][place] + 1:
            at -= 1
            states[at] = "missing"
        else:
            place -= 1
            more.append((at, heard[place]))
    return states, more


def longest(missing_at):
    run = most = 0
    for one in missing_at:
        run = run + 1 if one else 0
        most = max(most, run)
    return most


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


def text(words):
    return [word for one in words for word in plain(one["text"])]


def lacks(words):
    """Which of the eleven words are missing or wrong."""
    said = plain("my brother takes it to the river " + LOST)
    states, _ = compare(said, text(words)[-25:])
    return [word for word, state in zip(said[7:], states[7:]) if state != "right"]


def show(words):
    return " ".join(words) or "nothing"


print("START", model, flush=True)
call = wav("call.wav")
again_good = True
for name, sound in {"saved clip": wav("clip.wav"), "whole Mac": wav("mac.wav")}.items():
    words = hear(sound)
    for one in heard_windows:
        print(f"  WINDOW {model} {name} {one['start']:.2f} to {one['end']:.2f}:", one["text"], flush=True)
    added = second_read(words, sound)
    whole = words + (added or [])
    print(f"PIECE {model} {name} | today lacks:", show(lacks(words)), "| read again lacks:", show(lacks(whole)),
          "| it adds:", " ".join(one["text"] for one in added) if added else added, flush=True)
    again_good = again_good and len(lacks(whole)) <= 1

piece = call[PIECE_AT:PIECE_AT + 30 * RATE]
turns = []
for _ in range(5):
    words = hear(piece)
    turns.append((len(lacks(words)), len(lacks(words + (second_read(words, piece) or [])))))
print(f"FIVE TIMES {model} | words lacking today, and after the second read:", turns, flush=True)
again_good = again_good and all(after <= 1 for _, after in turns)
spoken = json.loads((here / "spoken.json").read_text())["call"]
parts = [(plain(one["text"]), say(one["voice"], one["text"], trim=False)) for one in spoken]


def moved(sound, start, length, own, before, at):
    """One sentence that begins `at` seconds into a 30 s piece. Longest row missing, today and after the second read."""
    begin = start - round(at * RATE)
    piece = sound[begin:begin + 30 * RATE]
    inside = [word for n, word in enumerate(own) if at + length * (n + 0.5) / len(own) <= 29.6]
    if len(inside) < 3:
        return None
    words = hear(piece)
    added = second_read(words, piece)

    def row(found):
        heard = text(found)
        states, _ = compare(before[-8:] + inside, heard[-(len(inside) + 14):])
        return longest([state == "missing" for state in states[-len(inside):]])

    return len(inside), row(words), row(words + (added or [])), added is not None


number = next(n for n, one in enumerate(spoken) if one["id"] == "long-08")
own, part = parts[number]
loud_part = [n for n, value in enumerate(part) if abs(value) > 0.002]
length = (loud_part[-1] - loud_part[0]) / RATE
before = parts[number - 1][0]
start = PIECE_AT + round(27.21 * RATE)
steps = []
for turn in range(111):
    at = 24 + turn * 0.05
    one = moved(call, start, length, own, before, at)
    if one:
        steps.append((at, *one))
bad = [one for one in steps if one[2] >= 3]
print(f"LOST SENTENCE {model} | places {len(steps)} with at least three words, from 24 to 29.5 s | three or more words in a row missing today: {len(bad)}, after the second read: "
      f"{sum(one[3] >= 3 for one in steps)} | read again {sum(one[4] for one in steps)}", flush=True)
print("  at:", " ".join(f"{one[0]:.2f} ({one[2]} of {one[1]}, then {one[3]})" for one in bad) or "none", flush=True)

line, starts = [], []
for _, one in parts:
    starts.append(len(line))
    line = line + one + [0.0] * round(0.3 * RATE)
tries = [(n, 24 + turn * 0.25) for n in range(len(parts)) if n != number and starts[n] > 29.6 * RATE and starts[n] + 7 * RATE < len(line)
         for turn in range(23)]
draw.shuffle(tries)
until, others = time.time() + 1000, {}
for n, at in tries:
    if time.time() > until:
        break
    sound = parts[n][1]
    loud_part = [k for k, value in enumerate(sound) if abs(value) > 0.002]
    got = moved(line, starts[n] + loud_part[0], (loud_part[-1] - loud_part[0]) / RATE, parts[n][0], parts[n - 1][0], at)
    if not got:
        continue
    place = others.setdefault(int(at), [0, 0, 0, set()])
    place[0] += 1
    place[1] += got[1] >= 3
    place[2] += got[2] >= 3
    if got[1] >= 3:
        place[3].add(spoken[n]["id"])
        print(f"  OTHER SENTENCE {model} {spoken[n]['id']} begins at {at:.2f} s | row missing {got[1]} of {got[0]}, after the second read {got[2]}", flush=True)
for at, (many, bad_, after, which) in sorted(others.items()):
    print(f"OTHER SENTENCES {model} | begin in second {at} | places {many} | three or more in a row missing today: {bad_}, after the second read: {after} | sentences {len(which)}", flush=True)
every = [sum(one[k] for one in others.values()) for k in range(3)]
print(f"OTHER SENTENCES {model} ALL | places {every[0]} | today {every[1]} | after the second read {every[2]}", flush=True)


def stream(order, pause):
    sound, words = [], []
    for number in order:
        own, part = parts[number]
        words += [((len(sound) + len(part) * (n + 0.5) / len(own)) / RATE, word) for n, word in enumerate(own)]
        sound = sound + part + [0.0] * round(pause * RATE)
    return sound, words


orders = [list(range(len(parts)))]
for _ in range(3):
    orders.append(draw.sample(orders[0], len(parts)))
streams = [stream(order, pause) for order, pause in zip(orders, (0.3, 0.1, 0.3, 0.1))]
places = [(n, start) for n, (sound, _) in enumerate(streams) for start in range(0, len(sound) - 30 * RATE, 2 * RATE // 5)]
draw.shuffle(places)
repeated, tried, until = 0, 0, time.time() + 420
for n, start in places[:300]:
    if time.time() > until:
        break
    piece = streams[n][0][start:start + 30 * RATE]
    repeated += second_read(hear(piece), piece) is not None
    tried += 1


def middle(name, place):
    values = sorted(one[place] for one in spent[name])
    return values[len(values) // 2] if values else 0.0


share = repeated / max(1, tried)
print(f"COST {model} | a 30 s piece: {middle('first', 0):.0f} ms, {middle('first', 1):.0f} ms of processor | shorter readings, mostly the last 14.8 s: "
      f"{middle('again', 0):.0f} ms, {middle('again', 1):.0f} ms of processor | read again {repeated} of {tried} pieces | "
      f"for an hour of nonstop speech about {120 * share * middle('again', 1) / 1000:.1f} s of processor more, on top of {120 * middle('first', 1) / 1000:.1f} s", flush=True)
print(f"RESULT {model}: the second read is", "GOOD" if again_good and not any(one[3] >= 3 for one in steps) and every[2] <= every[1] / 5 else "NOT GOOD",
      f"| the piece {again_good} | the lost sentence moved: {len(bad)} of {len(steps)} places lose it today, {sum(one[3] >= 3 for one in steps)} after | other sentences {every[1]} of {every[0]} today, {every[2]} after", flush=True)
print(f"BAR {model} | added {len(bar['added'])} times, least sure {min(bar['added'], default=None)} | refused {len(bar['refused'])} times, surest {max(bar['refused'], default=None)} | would be refused without punctuation: {bar['only with marks']}", flush=True)
print("DONE", model, "reads", count, "in", round(time.time() - began), "s", flush=True)
engine.stdin.close()
sys.exit(0)
