"""Does the second read add words that nobody said, or write a word twice?

 REPEATED  sentences with a word said two or three times in a row, begun 24 to 29 s into a 30 s piece,
           so the repeated word meets the end of a reading window in many ways
 ENDINGS   speech up to about 24 s, then six seconds of silence, room noise, typing, music, a hum or a
           beep every second, each at three loudnesses. After the speech nobody says anything
Every word that the second read adds is compared with what was said up to there. EXTRA are words that
weren't said, or were said fewer times, beyond those today's reading already has.

Limit, written before the first run: one EXTRA word makes it NOT GOOD. A word cut in half by the end of
the piece is listed as CUT, not as EXTRA: any reading can hear a cut word wrongly.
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
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12", "seven": "7", "two": "2", "one": "1", "four": "4", "nine": "9"}
began, count = time.time(), 0
draw = random.Random(1226)
heard_windows, spent = [], {"first": [], "again": []}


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
spoken = json.loads((here / "spoken.json").read_text())["call"]
before = [(plain(one["text"]), say(one["voice"], one["text"])) for one in spoken if one["voice"] == "Karen"][1:8]
REPEATED = ["No, no, thanks.", "No, no, no, that is fine.", "Yes, yes, we can go.", "The code is four four nine nine two.",
            "It was very, very cold.", "Wait, wait, I see it now.", "Bye, bye, see you soon.", "That that he said was right."]


def quiet(seconds):
    return [draw.uniform(-1, 1) * 0.0001 for _ in range(round(seconds * RATE))]


def talk(length):
    """Whole sentences that end exactly at this moment, and their words. The first one may be cut."""
    sound, words, n = [], [], draw.randrange(len(before))
    while len(sound) < length * RATE:
        own, part = before[n % len(before)]
        sound, words, n = part + quiet(0.3) + sound, own + words, n + 1
    sound = sound[:-round(0.3 * RATE)]
    sound = quiet(length - len(sound) / RATE) + sound if len(sound) < length * RATE else sound
    return sound[len(sound) - round(length * RATE):], words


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


def extra(words, added, said):
    """Words that only the second read has and nobody said. Also what was missing before and after it."""
    now, gone = beyond(said[-25:], text(words))
    then, left = beyond(said[-25:], text(words + added))
    for word in now:
        if word in then:
            then.remove(word)
    return then, gone, left


if plain("Four four nine, 10") != plain("449 ten"):
    raise SystemExit("STOPPED, numbers are compared wrongly")
for heard, wanted in (("no no thanks", []), ("no no no thanks", ["no"]), ("no no thanks yeah", ["yeah"]), ("no thanks", [])):
    said = plain("the soup needs salt no no thanks")
    found = beyond(said, plain("a dog the soup needs salt " + heard))[0]
    if found != wanted:
        raise SystemExit(f"STOPPED, this script counts wrongly: {heard}, {found}")

tried = again_count = 0
wrong, cut_words, helped = [], [], 0
for line in REPEATED:
    own, part = plain(line), say("Karen", line)
    for turn in range(21):
        at = 24 + turn * 0.25
        for pause in (0.3, 0.05):
            lead, said = talk(at - pause)
            sound = (lead + quiet(pause) + part + quiet(6))[:30 * RATE]
            over = at + len(part) / RATE > 30
            words = hear(sound)
            added = second_read(words, sound)
            tried, again_count = tried + 1, again_count + (added is not None)
            if not added:
                continue
            inside = own if not over else own[:max(0, math.ceil(len(own) * (30 - at) * RATE / len(part)))]
            more, gone, left = extra(words, added, said + inside)
            helped += len(left) < len(gone)
            if more:
                (cut_words if over and len(more) == 1 and more[0] == text(added)[-1] else wrong).append(more)
            print(f"  REPEATED {model} '{line}' at {at:.2f} s, pause {pause} | today ends with: {' '.join(text(words)[-6:])} | adds: {' '.join(text(added))} | "
                  f"extra: {show(more)} | missing before {len(gone)}, after {len(left)}", flush=True)
print(f"REPEATED {model} | pieces {tried} | read again {again_count} | words brought back in {helped} | EXTRA in {len(wrong)}: {wrong} | CUT {len(cut_words)}: {cut_words}", flush=True)
repeated_wrong = len(wrong)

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
tried = again_count = invented = 0
for name, end in ends.items():
    for loud in (1, 0.3, 0.1):
        for place in (23.6, 24, 24.4, 24.8, 25.2, 25.6, 26, 26.4, 26.8, 27.2):
            lead, said = talk(place)
            sound = (lead + quiet(0.2) + [value * loud for value in end] + quiet(1))[:30 * RATE]
            words = hear(sound)
            added = second_read(words, sound)
            tried, again_count = tried + 1, again_count + (added is not None)
            if added:
                more, gone, left = extra(words, added, said)
                invented += len(more) > 0
                print(f"  ENDING {model} {name} x{loud}, speech ends at {place} s | today ends with: {' '.join(text(words)[-6:])} | adds: {' '.join(text(added))} | "
                      f"extra: {show(more)} | missing before {len(gone)}, after {len(left)}", flush=True)
print(f"ENDINGS {model} | pieces {tried} | read again {again_count} | EXTRA words in {invented}", flush=True)
print(f"BAR {model} | added {len(bar['added'])} times, least sure {min(bar['added'], default=None)} | refused {len(bar['refused'])} times, surest {max(bar['refused'], default=None)} | would be refused without punctuation: {bar['only with marks']}", flush=True)
print(f"RESULT {model}: {'GOOD' if not repeated_wrong and not invented else 'NOT GOOD'} | pieces with extra words: repeated {repeated_wrong}, endings {invented}", flush=True)
print("DONE", model, "reads", count, "in", round(time.time() - began), "s", flush=True)
engine.stdin.close()
sys.exit(0)
