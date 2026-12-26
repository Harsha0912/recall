"""Which repair brings back a sentence that the published Recall 1.0.3 left out of a transcript?

A made-up browser call on macOS 26. Eleven words at the end of a 30 s piece are in the saved sound and
missing in the text. Three ways are compared, always on the same sound:
 today    30 s pieces, read as they are
 again    the same, and the last 14.8 s are read once more if there is sound after the last word
 shorter  pieces of 27.5 s

1. THE PIECE: Recall's saved clip and the whole Mac's sound with the same cut. Also what each window
   of the speech package heard by itself, and the piece moved by up to 1.2 s either way.
2. THE CALL: the whole made-up call, cut by Recall's own rules with either limit.
3. ANYWHERE: the call's sentences in four orders, 0.3 or 0.1 s apart. Pieces begin every 0.4 s, in a
   mixed order, so a run that stops early is still fair. Words within 0.5 s of a cut aren't counted.
   This is a share of pieces with made-up speech, not of real calls.

Limits, written before the first run:
 A repair is GOOD if the piece, in both sounds, has at least ten of the eleven words, if ANYWHERE it leaves at most a
 fifth of the words that today's way loses in rows of three or more, and if it adds no more words
 that weren't said than today's way, by at most 1 in 2000. For "again", no word may be doubled.
 ANYWHERE counts with at least 400 places. If today's way loses no row of three there, only the
 piece decides, and the result says so.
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
heard_windows = []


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


def cuts(sound, limit):
    """Recall's own rule: at 0.3 s of quiet once a piece is 20 s long, otherwise at the limit."""
    places, start, quiet = [0], 0, 0
    for n, loud in enumerate(loud_frames(sound)):
        quiet = 0 if loud else quiet + 1
        length = (n + 1 - start) * FRAME
        if quiet >= 10 and length >= 20 * RATE or length >= limit * RATE:
            places.append((n + 1) * FRAME)
            start, quiet = n + 1, 0
    return places + ([len(sound)] if len(sound) - places[-1] > RATE else [])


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
    for label, first, last in (("seconds 15 to 30", 15, 30), ("the last 14 s", 16, 30), ("cut to 27.5 s", 0, 27.5)):
        found = hear(sound[round(first * RATE):round(last * RATE)])
        print(f"  PART {model} {name}, {label} | ends with:", show(text(found)[-14:]), flush=True)

cut_ = PIECE_AT + round(27.5 * RATE)
two = hear(call[PIECE_AT:cut_]) + hear(call[cut_:cut_ + round(2.5 * RATE)])
print(f"PIECE {model} whole Mac | in pieces of 27.5 s lacks:", show(lacks(two)), "| ends with:", show(text(two)[-14:]), flush=True)
shorter_good = len(lacks(two)) <= 1
for turn in range(-12, 13):
    begin = PIECE_AT + turn * RATE // 10
    sound = call[begin:begin + 30 * RATE]
    words = hear(sound)
    added = second_read(words, sound)
    print(f"  SHIFT {model} {turn / 10:+.1f} s, words over the piece's end are missing in both | today lacks:", show(lacks(words)), "| read again lacks:", show(lacks(words + (added or []))), flush=True)

spoken = json.loads((here / "spoken.json").read_text())["call"]
parts = [(plain(one["text"]), say(one["voice"], one["text"], trim=False)) for one in spoken]
said_in_call = [word for own, _ in parts for word in own]
loud = loud_frames(call)
end = next((n for n in range(2000, len(loud) - 100) if not any(loud[n:n + 100])), len(loud))
speech = call[:end * FRAME]
for limit in (30, 27.5):
    found = {"today": [], "read again": []}
    places = cuts(speech, limit)
    for a, b in zip(places, places[1:]):
        words = hear(speech[a:b])
        found["today"] += text(words)
        found["read again"] += text(words + (second_read(words, speech[a:b]) or []))
    for way, heard in found.items():
        states, more = compare(said_in_call, heard)
        gone = [state == "missing" for state in states]
        print(f"CALL {model} pieces of {limit} s, {way} | pieces {len(places) - 1} | missing {sum(gone)} | longest row {longest(gone)} | "
              f"wrong {states.count('wrong')} | added {len(more)}", flush=True)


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
sums = {way: {"places": 0, "words": 0, "missing": 0, "rows": 0, "in_rows": 0, "more": 0} for way in ("today", "again", "shorter")}
doubled, until = 0, time.time() + 2100
for n, start in places:
    if time.time() > until:
        break
    sound, times = streams[n]
    piece = sound[start:start + 30 * RATE]
    short = start + round(27.5 * RATE)
    first = hear(piece)
    added = second_read(first, piece) or []
    found = {"today": first, "again": first + added, "shorter": hear(piece[:round(27.5 * RATE)]) + hear(sound[short:start + 30 * RATE])}
    inside = [word for at, word in times if start / RATE + 0.5 <= at <= start / RATE + 29.5]
    lost = {}
    for way, words in found.items():
        states, more = compare(inside, text(words))
        gone = [state == "missing" for state in states]
        rows, run = [], 0
        for one in gone + [False]:
            if one:
                run += 1
            else:
                rows += [run] if run >= 3 else []
                run = 0
        inner = [at for at, _ in more if 2 < at < len(inside) - 2]
        lost[way] = " ".join(word for word, one in zip(inside, gone) if one)
        for key, value in (("places", 1), ("words", len(inside)), ("missing", sum(gone)), ("rows", len(rows)), ("in_rows", sum(rows)), ("more", len(inner))):
            sums[way][key] += value
        if inner:
            print(f"  NOT SAID {model} {way} | order {n} from {start / RATE:.1f} s |", " ".join(word for at, word in more if 2 < at < len(inside) - 2), flush=True)
        if rows:
            print(f"  LOST {model} {way} | order {n} from {start / RATE:.1f} s | {lost[way]}", flush=True)
    if added:
        tail, new = text(first), text(added)
        doubled += any(tail[-size:] == new[:size] for size in range(2, 1 + min(len(tail), len(new))))
for way, row in sums.items():
    print(f"ANYWHERE {model} {way} | places {row['places']} | words {row['words']} | missing {row['missing']} | "
          f"rows of three or more {row['rows']} with {row['in_rows']} words | words not said {row['more']}", flush=True)
print("ANYWHERE doubled by the second read", doubled, flush=True)

today = sums["today"]
enough = today["places"] >= 400
for way, piece_good in (("again", again_good), ("shorter", shorter_good)):
    row = sums[way]
    fewer = row["in_rows"] <= today["in_rows"] / 5
    clean = row["more"] <= today["more"] + row["words"] / 2000 and (way != "again" or doubled == 0)
    word = "NOTHING COUNTS" if not enough else "GOOD" if piece_good and fewer and clean else "NOT GOOD"
    print(f"RESULT {model} {way}: {word} | the piece {piece_good} | fewer rows {fewer if today['in_rows'] else 'nothing to repair there'} | nothing added {clean}", flush=True)
print(f"BAR {model} | added {len(bar['added'])} times, least sure {min(bar['added'], default=None)} | refused {len(bar['refused'])} times, surest {max(bar['refused'], default=None)} | would be refused without punctuation: {bar['only with marks']}", flush=True)
print("DONE", model, "reads", count, "in", round(time.time() - began), "s", flush=True)
engine.stdin.close()
sys.exit(0 if enough else 1)
