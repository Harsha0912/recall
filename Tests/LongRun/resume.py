import array, datetime, json, os, pathlib, random, re, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request, wave

work = pathlib.Path(sys.argv[1])
stage, data, app = work / "stage", work / "data", work / "Recall.app"
PORT, RATE, GAP = 48733, 22050, 0.22
PAUSES = [1, 3, 10] * 5
NOUNS = "lantern harbor copper orchard bicycle blanket window mountain pencil kitchen tiger garden violin hammer curtain island pepper wagon mirror engine ladder pillow river basket candle dragon feather guitar helmet jacket kettle lemon magnet needle onion parrot rocket saddle tunnel umbrella valley whistle zebra button castle diamond elbow giraffe hotel jungle koala lobster monkey".split()
env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE=f"resumetest.{os.getpid()}")
count = 0


def say(*parts):
    print(*parts, flush=True)


def speak(noun):
    file = work / "nouns" / f"{noun}.wav"
    subprocess.run(["/usr/bin/say", "-v", "Samantha", "-r", "170", "-o", str(file), f"--data-format=LEI16@{RATE}", noun], check=True)
    with wave.open(str(file)) as sound:
        samples = array.array("h", sound.readframes(sound.getnframes()))
    loud = [i for i, value in enumerate(samples) if abs(value) > 250]
    return samples[max(0, loud[0] - 200):loud[-1] + 900]


def line(name, nouns):
    out, starts = array.array("h"), []
    for noun in nouns:
        starts.append(len(out) / RATE)
        out.extend(voices[noun])
        out.extend(array.array("h", [0]) * int(GAP * RATE))
    with wave.open(str(stage / name), "wb") as sound:
        sound.setnchannels(1)
        sound.setsampwidth(2)
        sound.setframerate(RATE)
        sound.writeframes(out.tobytes())
    return starts, len(out) / RATE


def play(name):
    global count
    count += 1
    part = stage / "play.part"
    part.write_text(f"{count} {name}")
    part.replace(stage / "play")
    word = "stopped" if name == "stop" else "started"
    for _ in range(400):
        for text in (stage / "player.log").read_text().splitlines():
            at, *rest = text.split()
            if rest[:2] == [word, str(count)]:
                return float(at)
        time.sleep(0.005)
    raise SystemExit(f"THE PLAYER DID NOT ANSWER {name}")


def command(*parts, limit=60):
    done = subprocess.run([str(app / "Contents/MacOS/recall"), *parts], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit)
    return (done.stdout + done.stderr).strip().replace("\n", " | ")


def status():
    try:
        return json.loads((data / "app-status.json").read_text())
    except (OSError, ValueError):
        return {}


def reached(state, limit=30):
    end = time.time() + limit
    while time.time() < end:
        if status().get("state") == state:
            return time.time()
        time.sleep(0.02)
    return None


def stamp(moment):
    return datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def entries(since, until):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}/v1/transcript?" + urllib.parse.urlencode({"since": stamp(since), "until": stamp(until), "limit": 2000}))
    request.add_header("Authorization", "Bearer " + (data / "server-token").read_text().strip())
    with urllib.request.urlopen(request, timeout=60) as reply:
        found = []

        def look(value):
            if isinstance(value, dict):
                if isinstance(value.get("text"), str) and value.get("startedAt"):
                    found.append((datetime.datetime.fromisoformat(value["startedAt"].replace("Z", "+00:00")).timestamp(), value["text"]))
                else:
                    [look(part) for part in value.values()]
            elif isinstance(value, list):
                [look(part) for part in value]

        look(json.loads(reply.read()))
        return found


def heard(text):
    words = set(re.findall("[a-z]+", text.lower()))
    return {noun for noun in NOUNS if noun in words or noun + "s" in words}


(work / "nouns").mkdir()
voices = {noun: speak(noun) for noun in NOUNS}
data.mkdir(mode=0o700)
config = data / "config.json"
config.write_text(json.dumps({"server": {"enabled": True, "port": PORT}}))
config.chmod(0o600)
say(subprocess.run([str(work / "hands"), "access"], capture_output=True, text=True).stdout.strip(), "(mic 3 means allowed)")
subprocess.run(["/usr/bin/open", str(stage / "Voice.app")])
time.sleep(4)
plans = []
for number, pause in enumerate(PAUSES):
    nouns = random.Random(number + 100).sample(NOUNS, 40)
    plans.append({"pause": pause, "before": nouns[:8], "during": nouns[8:22], "after": nouns[22:]})
    for part in ("before", "during", "after"):
        plans[-1][part + "At"], plans[-1][part + "Long"] = line(f"{part}{number}.wav", plans[-1][part])
began = time.time()
clear = [heard(command("transcribe", str(stage / f"after{number}.wav"), limit=900)) for number in range(3)]
say("CLEAR FILE, words understood", [f"{len(set(plans[n]['after']) & clear[n])} of {len(plans[n]['after'])}" for n in range(3)], "seconds", round(time.time() - began))
recall = subprocess.Popen([str(app / "Contents/MacOS/RecallApp")], env=env, stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
threading.Thread(target=recall.wait, daemon=True).start()
try:
    time.sleep(10)
    for title in ("Start recording", "Done"):
        say(subprocess.run([str(work / "hands"), "press", str(recall.pid), title], capture_output=True, text=True).stdout.strip())
        time.sleep(3)
    say("CALL MODE", command("call-mode", "on")[:200])
    if not reached("recording", 60):
        raise SystemExit(f"NOT RECORDING {status().get('state')} {status().get('message')}")
    time.sleep(8)
    for number, plan in enumerate(plans):
        plan["from"] = play(f"before{number}.wav")
        time.sleep(plan["beforeLong"] + 3)
        asked = time.time()
        command("pause")
        paused = reached("paused")
        play(f"during{number}.wav")
        time.sleep(max(0, plan["pause"] - (time.time() - (paused or asked))))
        play("stop")
        plan["resumeAt"] = time.time()
        command("resume")
        plan["commandDone"] = time.time()
        plan["afterFrom"] = play(f"after{number}.wav")
        again = reached("recording")
        plan["pausedAfter"] = round(paused - asked, 2) if paused else None
        plan["recordingAfter"] = round(again - plan["resumeAt"], 2) if again else None
        time.sleep(max(0, plan["afterFrom"] + plan["afterLong"] + 5 - time.time()))
        plan["to"] = time.time()
    last, quiet = -1, 0
    for _ in range(40):
        time.sleep(5)
        size = len(entries(plans[0]["from"] - 5, time.time()))
        quiet = quiet + 1 if size == last else 0
        last = size
        if quiet >= 6:
            break
    good = late = none = extra = 0
    for number, plan in enumerate(plans):
        rows = entries(plan["from"] - 3, plan["to"])
        words = heard(" ".join(text for _, text in rows))
        after = [noun in words for noun in plan["after"]]
        first = after.index(True) if any(after) else None
        inside = [noun for noun in plan["during"] if noun in words]
        extra += len(inside)
        none += first is None
        good += first == 0
        late += bool(first)
        starts = [round(at - plan["resumeAt"], 1) for at, _ in rows if at >= plan["resumeAt"] - 1]
        say("ROUND", number + 1, json.dumps({
            "pause": plan["pause"], "before": f"{sum(n in words for n in plan['before'])}/8", "during": len(inside), "after": f"{sum(after)}/{len(after)}",
            "first_word_heard": None if first is None else first + 1, "speech_began_after_resume_s": round(plan["afterFrom"] - plan["resumeAt"], 2),
            "first_heard_word_began_after_resume_s": None if first is None else round(plan["afterFrom"] - plan["resumeAt"] + plan["afterAt"][first], 2),
            "saved_clip_starts_after_resume_s": starts[:3], "status_paused_after_s": plan["pausedAfter"], "status_recording_after_s": plan["recordingAfter"],
        }))
        if number < 3 or first is None or inside:
            say("  TEXT", " / ".join(text for _, text in rows)[:500])
            say("  SAID AFTER", " ".join(plan["after"]))
    say("RESULT rounds", len(plans), "first word kept", good, "started late", late, "nothing after Resume", none, "words from inside a pause", extra)
    for text in status().get("sources") or []:
        if "audio" in text.lower() or "system" in text.lower() or "mic" in text.lower():
            say("  LINE", text.replace("\n", " ")[:260])
finally:
    command("quit")
    time.sleep(3)
    if recall.poll() is None:
        recall.kill()
    text = (work / "app.log").read_text(errors="replace").strip()
    say("APPLOG", text[-300:].replace("\n", " | "))
    subprocess.run(["/usr/bin/pkill", "-x", "Voice"])
say("RESUME DONE")
