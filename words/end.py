"""Do words at the end of a piece of speech go missing when the last window is short?

A piece longer than 15 s is read in windows of 14.88 s that start every 12.88 s. Every piece here
ends with one made-up sentence. Only its words are counted.

Shapes: the piece's length, the quiet after the last word, and whether its last window is short.
Each one with three gaps before the last sentence and four loudnesses. One block is one sentence in
all of them. Blocks are whole or not counted.

Before that, the MOVE: the sentences of a made-up call in the call's order, 0.3 or 0.1 s apart, in
30 s pieces that begin a little later each time, so that one sentence starts 26 to 28.6 s into the
piece and is cut by its end. Only words that are over 0.4 s before the end are counted.

Limits, written before the first run, for each model:
 MOVE       SHOWN if in one piece or more at least 3 words in a row are missing that the second read
            has. It says that the fault exists, not how often it happens in real calls
 PROVEN     in the shapes with a short last window at least 3 times the share of missing words of the
            other shapes, at least 2 points more, and in at least 3 different sentences words that a
            second read of the piece's last 14.8 s has
 The second read, by the rule of Recall's planned repair, is GOOD if it leaves at most a third of
            the missing words, adds no word that wasn't said, and adds nothing at all to pieces that
            end with silence, room noise, typing, music or a hum
 Nothing counts with fewer than 5 blocks, or if a control doesn't name the words left out on purpose.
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
import wave

if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
work, reader, recall, model = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
here = pathlib.Path(__file__).resolve().parent
RATE, FRAME = 16000, 480
SHAPES = [("12 s", 12, 0.2, False), ("15.4 s", 15.4, 0.2, True), ("16.5 s", 16.5, 0.2, True),
          ("18 s, 3 s quiet", 18, 3.0, True), ("27.5 s", 27.5, 0.2, False), ("28.3 s", 28.3, 0.2, True),
          ("29.2 s", 29.2, 0.2, True), ("30 s", 30, 0.2, True)]
GAPS = (0.25, 1.0, 2.5)
LOUD = (1, 0.1, 0.04, 0.02)
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12", "seven": "7", "two": "2", "one": "1"}
began, count = time.time(), 0
draw = random.Random(1226)


def plain(text):
    return [SAME.get(word, word) for word in re.sub(r"[^a-z0-9' ]+", " ", text.lower().replace("\u2019", "'")).split()]


def say(voice, text, trim=True):
    file = work / "say.wav"
    subprocess.run(["/usr/bin/say", "-v", voice, "--file-format=WAVE", f"--data-format=LEI16@{RATE}", "-o", file, text],
                   check=True, timeout=120)
    with wave.open(str(file)) as one:
        sound = array.array("h", one.readframes(one.getnframes()))
    file.unlink()
    if not trim:
        return [value / 32768 for value in sound]
    loud = [n for n, value in enumerate(sound) if abs(value) > 40]
    return [value / 32768 for value in sound[loud[0]:loud[-1] + 1]]


engine = subprocess.Popen([reader, model], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
for line in engine.stdout:
    if line.strip() == "READY":
        break
else:
    raise SystemExit("STOPPED, the model didn't load")


def hear(sound):
    global count
    count += 1
    file = work / "piece.raw"
    file.write_bytes(array.array("f", sound).tobytes())
    engine.stdin.write(f"{file}\n")
    engine.stdin.flush()
    for line in engine.stdout:
        if line.startswith("HEARD "):
            return json.loads(line[6:])["words"]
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


def second_read(words, sound):
    """The planned repair. Returns the words it adds, or None if it doesn't read again."""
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
        again = again[min(same, key=lambda n: abs(again[n]["start"] - last["start"])) + 1:]
    return [one for one in again if one["start"] >= last["end"] and seconds(one["start"], one["end"] + 0.3) > 0]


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


def result(before, said, words):
    """Missing and wrong words of the last sentence, and words added in or after it."""
    heard = [word for one in words for word in plain(one["text"])]
    states, more = compare(before + said, heard)
    own = states[len(before):]
    return ([word for word, state in zip(said, own) if state == "missing"],
            [word for word, state in zip(said, own) if state == "wrong"],
            [word for at, word in more if at > len(before)])


def quiet(seconds):
    return [draw.uniform(-1, 1) * 0.0001 for _ in range(int(seconds * RATE))]


def piece(talk, gap, last, length, after):
    """Speech up to a gap, then the last sentence, then quiet. Also the whole words before the gap."""
    start = round((length - after) * RATE) - len(last)
    room = start - round(gap * RATE)
    sound, said = [], []
    for words, part in reversed(talk):
        need = room - len(sound)
        if need <= 0:
            break
        whole = len(part) <= need
        sound = part[-need:] + (quiet(0.15) if sound else []) + sound
        said = (words if whole else words[-max(0, int(len(words) * need / len(part)) - 1):] if need > RATE else []) + said
        sound = sound[-room:]
    sound = [0.0] * (room - len(sound)) + sound
    return sound + quiet(gap) + last + quiet(after + 0.01), said


def cut(sound, length):
    return sound[:round(length * RATE)]


spoken = json.loads((here / "spoken.json").read_text())
opener = spoken["before"]
lasts = [{"id": f"last-{n:02}", **one} for n, one in enumerate(spoken["last"])]
voices = {}
for voice in sorted({one["voice"] for one in lasts}):
    voices[voice] = [(plain(text), say(voice, text)) for text in opener]
said = {one["id"]: say(one["voice"], one["text"]) for one in lasts}
print("START", model, len(lasts), "last sentences,", len(SHAPES) * len(GAPS) * len(LOUD), "pieces each", flush=True)


def talk_for(one):
    return voices[one["voice"]] * 2


def control(name, out):
    """The last words left out on purpose have to be named, in at least two of three sentences."""
    good = 0
    for one in lasts[:3]:
        full = plain(one["text"])
        gone = full if out is None else full[-out:]
        rest = one["text"].rstrip(".").split()[:len(full) - len(gone)]
        sound, before = piece(talk_for(one), 0.25, say(one["voice"], " ".join(rest) + ".") if rest else [0.0] * RATE, 12, 0.2)
        missing = result(before[-15:], full, hear(cut(sound, 12)))[0]
        good += missing == gone
        print("CONTROL", name, "| left out on purpose:", " ".join(gone), "| named:", " ".join(missing) or "nothing", flush=True)
    print("CONTROL", name, "GOOD" if good >= 2 else "BAD", good, "of 3", flush=True)
    return good >= 2


controls = [control("one word", 1), control("two words", 2), control("whole sentence", None)]

def longest(missing_at):
    run = most = 0
    for one in missing_at:
        run = run + 1 if one else 0
        most = max(most, run)
    return most


def move():
    """Every sentence of the call at many places near the end of a 30 s piece."""
    order = spoken["call"]
    parts = [say(one["voice"], one["text"], trim=False) for one in order]
    until = time.time() + 1000
    shown, tried, sentences, moved = 0, 0, set(), {}
    for pause, step in ((0.3, 0.1), (0.1, 0.2)):
        sound, starts, times = [], [], []
        for number, (one, part) in enumerate(zip(order, parts)):
            starts.append(len(sound))
            own = plain(one["text"])
            times += [((len(sound) + len(part) * (n + 0.5) / len(own)) / RATE, word, number) for n, word in enumerate(own)]
            sound = sound + part + [0.0] * round(pause * RATE)
        places = [n for n in range(len(order)) if starts[n] > 28.7 * RATE and starts[n] + 5 * RATE < len(sound)]
        special = [n for n in places if order[n]["id"] == "long-08"]
        for number in special + [n for n in places if n not in special]:
            own_step = 0.04 if number in special else step
            for turn in range(int(2.6 / own_step) + 1):
                if time.time() > until:
                    print("NO TIME in the move", flush=True)
                    return shown, tried, len(sentences)
                at = 26 + turn * own_step
                begin = starts[number] - round(at * RATE)
                cut_ = sound[begin:begin + 30 * RATE]
                inside = [one for one in times if begin / RATE + 0.4 <= one[0] <= begin / RATE + 29.6]
                before = [one[1] for one in inside if one[2] < number]
                own = [one[1] for one in inside if one[2] == number]
                if not own:
                    continue
                words = hear(cut_)

                def lost(found):
                    states, _ = compare(before[-15:] + own, [word for one in found for word in plain(one["text"])])
                    return [state == "missing" for state in states[-len(own):]]

                first = lost(words)
                tried += 1
                if any(first):
                    added = second_read(words, cut_)
                    second = lost(words + (added or []))
                    helped = longest(first) >= 3 and longest(second) < 3
                    shown += helped
                    if helped:
                        sentences.add(order[number]["id"])
                    if longest(first) >= 2 or helped:
                        print("  MOVED", model, order[number]["id"], f"pause {pause} | starts at {at:.2f} s | missing:",
                              " ".join(word for word, gone in zip(own, first) if gone), "| after the second read:",
                              " ".join(word for word, gone in zip(own, second) if gone) or "nothing", flush=True)
                key = (pause, round(at * 2) / 2)
                row = moved.setdefault(key, [0, 0, 0, 0])
                row[0], row[1], row[2], row[3] = row[0] + 1, row[1] + len(own), row[2] + sum(first), row[3] + (longest(first) >= 3)
    for (pause, at), (pieces, words, gone, three) in sorted(moved.items()):
        print(f"MOVE {model} pause {pause} | starts near {at} s | pieces {pieces} | words {words} | missing {gone} | pieces with 3 in a row {three}", flush=True)
    return shown, tried, len(sentences)


move_shown, move_tried, move_sentences = move()
print(f"RESULT {model} MOVE: {'SHOWN' if move_shown else 'NOT SHOWN'} | {move_shown} of {move_tried} pieces, {move_sentences} sentences", flush=True)
blocks, lost_pieces = [], []
for one in lasts:
    if blocks and time.time() - began + 1.3 * blocks[-1][0]["took"] > 2500:
        print("NO TIME after", len(blocks), "sentences", flush=True)
        break
    start, rows, full = time.time(), [], plain(one["text"])
    for shape, length, after, short in SHAPES:
        for gap in GAPS:
            clean, before = piece(talk_for(one), gap, said[one["id"]], length, after)
            clean = cut(clean, length)
            for factor in LOUD:
                sound = [value * factor for value in clean]
                words = hear(sound)
                missing, wrong, more = result(before[-15:], full, words)
                added = second_read(words, sound)
                left, _, extra = result(before[-15:], full, words + (added or []))
                rows.append({"id": one["id"], "shape": shape, "short": short, "gap": gap, "loud": factor, "words": len(full),
                             "missing": len(missing), "wrong": len(wrong), "left": len(left), "again": added is not None,
                             "new": max(0, len(extra) - len(more)), "found": len(missing) - len(left)})
                if missing or (added and len(extra) > len(more)):
                    print("  LOST", model, one["id"], shape, f"| gap {gap} s | loudness {factor}, {level(said[one['id']]) + 20 * math.log10(factor):.0f} dB |",
                          " ".join(missing) or "nothing", "| after the second read:", " ".join(left) or "nothing",
                          "| said it adds:", " ".join(word["text"] for word in added) if added else added, flush=True)
                if len(missing) >= 2 and not left and (gap == GAPS[0] or len(lost_pieces) < 8):
                    lost_pieces.append((gap, one["id"], shape, factor, array.array("f", sound), before, full, len(missing)))
    rows[0]["took"] = time.time() - start
    blocks.append(rows)

rows = [row for block in blocks for row in block]


def share(chosen, key="missing"):
    words = sum(row["words"] for row in chosen)
    return 100 * sum(row[key] for row in chosen) / words if words else 0.0


def table(name, chosen):
    if chosen:
        print(f"TABLE {model} {name} | words {sum(row['words'] for row in chosen)} | missing {share(chosen):.1f}% | wrong {share(chosen, 'wrong'):.1f}% | "
              f"pieces with 1, 2, 3 or more missing: {sum(row['missing'] == 1 for row in chosen)}, {sum(row['missing'] == 2 for row in chosen)}, "
              f"{sum(row['missing'] >= 3 for row in chosen)} of {len(chosen)} | missing after the second read {share(chosen, 'left'):.1f}% | "
              f"read again {sum(row['again'] for row in chosen)} | new words never said {sum(row['new'] for row in chosen)}", flush=True)


for shape, *_ in SHAPES:
    table(shape, [row for row in rows if row["shape"] == shape])
for short in (True, False):
    for gap in GAPS:
        table(f"{'short last window' if short else 'other'}, gap {gap} s", [row for row in rows if row["short"] == short and row["gap"] == gap])
    for factor in LOUD:
        table(f"{'short last window' if short else 'other'}, loudness {factor}", [row for row in rows if row["short"] == short and row["loud"] == factor])
short, other = [row for row in rows if row["short"]], [row for row in rows if not row["short"]]
table("ALL short last window", short)
table("ALL other", other)
table("as the app can cut it: 28.3 to 30 s, gap 0.25 s", [row for row in rows if row["shape"] in ("28.3 s", "29.2 s", "30 s") and row["gap"] == 0.25])


def endings():
    three = 3 * RATE
    typing = quiet(3)
    for start in range(2000, three - 800, 3700):
        for n in range(400):
            typing[start + n] += draw.uniform(-0.3, 0.3) * math.exp(-n / 60)
    chords = [(262, 330, 392), (220, 262, 330), (294, 349, 440), (196, 247, 294)]
    music = [sum(math.sin(2 * math.pi * tone * n / RATE) for tone in chords[n * 4 // three]) * 0.06 for n in range(three)]
    return {"silence": [0.0] * three, "room noise": [draw.gauss(0, 0.006) for _ in range(three)], "typing": typing,
            "music": music, "hum": [0.05 * math.sin(2 * math.pi * 120 * n / RATE) for n in range(three)]}


invented = read_again = tried = 0
for name, end in endings().items():
    for one in lasts[:6]:
        base, _ = piece(talk_for(one), 0.25, said[one["id"]], 27, 0.2)
        for factor in (1, 0.1):
            sound = [value * factor for value in cut(base, 27)] + end
            words = hear(sound)
            added = second_read(words, sound)
            tried, read_again = tried + 1, read_again + (added is not None)
            before = words[-1]["end"] if words else 0
            if added:
                invented += len(added)
                print("  INVENTED", model, name, one["id"], "loudness", factor, "|", " ".join(f"{word['text']} ({word['sure']:.2f})" for word in added),
                      "| last word before ends at", round(before, 1), flush=True)
            if before > 27.3:
                print("  ALREADY INVENTED by the first read", model, name, one["id"], "|", words[-1]["text"], flush=True)
print("ENDINGS WITHOUT SPEECH", model, "tried", tried, "| read again", read_again, "| words added", invented, flush=True)

agree = 0
lost_pieces = sorted(lost_pieces, key=lambda one: one[0])[:8]
for gap, name, shape, factor, sound, before, full, many in lost_pieces:
    file = work / "piece.wav"
    with wave.open(str(file), "wb") as out:
        out.setparams((1, 2, RATE, 0, "NONE", ""))
        out.writeframes(array.array("h", (max(-32768, min(32767, round(value * 32768))) for value in sound)).tobytes())
    done = subprocess.run([recall, "transcribe", str(file), "--no-speakers", "--json", *(["--multilingual"] if model == "multilingual" else [])],
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=900)
    if done.returncode:
        print("PUBLISHED APP couldn't read it", (done.stdout + done.stderr)[-200:], flush=True)
        continue
    text = " ".join(json.loads(f'"{part}"') for part in re.findall(r'"text"\s*:\s*"((?:[^"\\]|\\.)*)"', done.stdout))
    missing = result(before[-15:], full, [{"text": text}])[0]
    agree += len(missing) >= 2
    print("PUBLISHED APP 1.0.3", name, shape, "gap", gap, "loudness", factor, "| missing here:", many, "| missing there:", " ".join(missing) or "nothing", flush=True)

losing = {row["id"] for row in short if row["found"] > 0}
enough = len(blocks) >= 5 and all(controls)
proven = share(short) >= 3 * share(other) and share(short) >= share(other) + 2 and len(losing) >= 3
new = sum(row["new"] for row in rows)
good = share(short, "left") <= share(short) / 3 and new == 0 and invented == 0
print(f"RESULT {model}: {'PROVEN' if proven else 'NOT PROVEN'}" if enough else f"RESULT {model}: NOTHING COUNTS",
      f"| blocks {len(blocks)} | missing {share(short):.1f}% with a short last window, {share(other):.1f}% without | sentences helped by the second read {len(losing)}",
      f"| the published app lacks them too in {agree} of {len(lost_pieces)}")
if enough:
    print(f"RESULT {model}: the second read is", "GOOD" if proven and good else "NOT GOOD" if proven else "NOT JUDGED",
          f"| missing after it {share(short, 'left'):.1f}% | words never said {new} | added to endings without speech {invented}")
print("DONE", model, "reads", count, "in", round(time.time() - began), "s", flush=True)
engine.stdin.close()
sys.exit(0 if enough else 1)
