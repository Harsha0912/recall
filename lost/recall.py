"""The red and green test: the piece that lost a sentence, read by Recall itself.

RED    the published 1.0.3 lacks at least three words in a row of the lost sentence, five times of five
GREEN  the commit with the second read has at least ten of the eleven words, five times of five
Both also read the saved clip, the same sound with the piece moved by up to half a second, and a
piece from the start of the call that never lost anything. There both have to say the same.
"""

import array
import json
import os
import pathlib
import re
import subprocess
import sys
import time
import wave

if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
work = pathlib.Path(sys.argv[1])
programs = {"1.0.3": sys.argv[2], "repaired": sys.argv[3]}
RATE = 16000
LOST = "two goats slept in the garden while the farmer fixed the"
PIECE_AT = 1051111
SAME = {"fourteen": "14", "eleven": "11", "ten": "10", "twelve": "12", "seven": "7", "two": "2", "one": "1"}


def plain(text):
    return [SAME.get(word, word) for word in re.sub(r"[^a-z0-9' ]+", " ", text.lower().replace("\u2019", "'")).split()]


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
    return array.array("h", data[at + 8:at + 8 + size - size % 2])


def read(program, file):
    began = time.time()
    done = subprocess.run([program, "transcribe", str(file), "--no-speakers", "--json"], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=900)
    if done.returncode:
        raise SystemExit("STOPPED, not read: " + (done.stdout + done.stderr)[-300:])
    found = " ".join(json.loads(f'"{part}"') for part in re.findall(r'"text"\s*:\s*"((?:[^"\\]|\\.)*)"', done.stdout))
    return plain(found), time.time() - began


def lacks(heard):
    said = plain("my brother takes it to the river " + LOST)
    states, _ = compare(said, heard[-25:])
    own = [state != "right" for state in states[7:]]
    return sum(own), longest(own)


for program in programs.values():
    read(program, work / "mac.wav")
results = {}
for name, program in programs.items():
    rows = []
    for _ in range(5):
        heard, took = read(program, work / "mac.wav")
        rows.append(lacks(heard))
        print(f"  {name} whole Mac, {took:.1f} s | words lacking {rows[-1][0]} | ends with:", " ".join(heard[-13:]), flush=True)
    results[name] = rows
    heard, _ = read(program, work / "clip.wav")
    print(f"  {name} saved clip | words lacking {lacks(heard)[0]} | ends with:", " ".join(heard[-13:]), flush=True)
    results[name + " clip"] = lacks(heard)

call = wav("call.wav")


def both(label, begin):
    file = work / "moved.wav"
    with wave.open(str(file), "wb") as out:
        out.setparams((1, 2, RATE, 0, "NONE", ""))
        out.writeframes(call[begin:begin + 30 * RATE].tobytes())
    heard = {name: read(program, file)[0] for name, program in programs.items()}
    print(f"  {label} | 1.0.3 ends with:", " ".join(heard["1.0.3"][-10:]), "| repaired ends with:", " ".join(heard["repaired"][-10:]),
          "| the same" if heard["1.0.3"] == heard["repaired"] else "| different", flush=True)
    return heard


for turn in range(-5, 6):
    both(f"moved {turn / 10:+.1f} s", PIECE_AT + turn * RATE // 10)
calm = both("a piece that never lost anything", PIECE_AT - 60 * RATE)
spoken = [word for one in json.loads((pathlib.Path(__file__).resolve().parent / "spoken.json").read_text())["call"] for word in plain(one["text"])]
whole = {}
for name, program in programs.items():
    heard, took = read(program, work / "call.wav")
    states, more = compare(spoken, heard)
    whole[name] = heard
    gone = [state == "missing" for state in states]
    print(f"CALL {name}, {took:.1f} s | words said {len(spoken)}, heard {len(heard)} | missing {sum(gone)}, longest row {longest(gone)} | wrong {states.count('wrong')} | "
          f"not said {len(more)}: {' '.join(word for _, word in more) or 'nothing'}", flush=True)
    print("  missing:", " ".join(word for word, one in zip(spoken, gone) if one) or "nothing", flush=True)
states, more = compare(whole["1.0.3"], whole["repaired"])
print("CALL the repaired version against 1.0.3 | words it lacks or changes:", " ".join(word for word, state in zip(whole["1.0.3"], states) if state != "right") or "none",
      "| words only it has:", " ".join(word for _, word in more) or "none", flush=True)
red = all(row >= 3 for _, row in results["1.0.3"])
green = all(gone <= 1 for gone, _ in results["repaired"]) and results["repaired clip"][0] <= 1
same = calm["1.0.3"] == calm["repaired"]
print(f"RESULT red on 1.0.3: {red} | green with the repair: {green} | the calm piece is the same: {same}", flush=True)
sys.exit(0 if red and green and same else 1)
