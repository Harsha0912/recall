import importlib.util
import json
from pathlib import Path
import shutil
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("rehearse", HERE / "rehearse.py")
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)
ASKS = ("wants to", "would like", "Allow", "Deny", "password", "keychain")


def look(work):
    shot = work / "screen.png"
    r.run("screencapture", "-x", shot, check=False)
    words = r.run(work / "words", shot, check=False, timeout=60).stdout.splitlines()
    return [(float(a), float(b), c) for a, b, c in (w.split(" ", 2) for w in words)]


def prompt(words):
    return " / ".join(t for _, _, t in words if any(a.lower() in t.lower() for a in ASKS))[:900]


def press(work, words, name):
    size = r.run("osascript", "-e", 'tell application "Finder" to get bounds of window of desktop').stdout.split(",")
    for x, y, text in words:
        if text.strip() == name:
            at = "{%d, %d}" % (x * int(size[2]), y * int(size[3]))
            return r.run("osascript", "-e", f'tell application "System Events" to click at {at}', check=False, timeout=20)
    return None


def keychain_ask(words):
    return any("keychain" in t.lower() for _, _, t in words)


def answer(work, words, name):
    if name == "Always Allow":
        r.run("osascript", "-e", f'tell application "System Events" to keystroke "{r.PASSWORD}"', check=False, timeout=20)
        time.sleep(1)
        words = look(work)
    done = press(work, words, name)
    time.sleep(2)
    return done is not None and done.returncode == 0


def answer_all(work, name, limit=45):
    seen, end = [], time.time() + limit
    while time.time() < end:
        words = look(work)
        if keychain_ask(words):
            seen.append({"text": prompt(words), "pressed": name, "worked": answer(work, words, name)})
        elif r.status().get("databaseOpen") or r.ready() and "Setup" not in (r.status().get("message") or "Setup"):
            break
        else:
            time.sleep(1)
    return seen


def facts():
    s = r.status()
    return {k: s.get(k) for k in ("state", "message", "accessibilityTrusted", "screenRecording", "microphone", "loginItem")}


def person(rig, work, name, old, new):
    def seed():
        thread = threading.Thread(target=lambda: r.cli("rehearsal", "--seed", "300", wait=60), daemon=True)
        thread.start()
        time.sleep(3)
        if keychain_ask(look(work)):
            r.say("command", person=name, asked=answer_all(work, "Always Allow", 12))
        thread.join(40)

    r.prepare(rig, old, old, seed=seed)
    before = r.keep()
    r.stop()
    shutil.rmtree(r.APP)
    r.run("ditto", new, r.APP)
    r.run("open", r.APP)
    time.sleep(6)
    words = look(work)
    r.say("first", person=name, prompt=prompt(words), all=[t for _, _, t in words][:45], status=facts())
    denied = answer_all(work, "Deny", 25)
    r.say("deny", person=name, asked=denied, status=facts(), database=(r.DATA / "recall.db").stat().st_size)
    r.stop()
    r.run("killall", "SecurityAgent", check=False)
    r.run("open", r.APP)
    time.sleep(4)
    allowed = answer_all(work, "Always Allow")
    r.say("allow", person=name, asked=allowed, status=facts())
    r.stop()
    r.run("open", r.APP)
    time.sleep(8)
    words = look(work)
    r.say("again", person=name, prompt=prompt(words), status=facts())
    said = []
    t = threading.Thread(target=lambda: said.append(r.cli("rehearsal", wait=60).stdout.strip()), daemon=True)
    t.start()
    time.sleep(3)
    asked = answer_all(work, "Always Allow", 25) if keychain_ask(look(work)) else []
    t.join(30)
    r.say("history", person=name, before=before["history"], after=said, commandAsked=asked)


def main(names):
    r.guard()
    work = Path("/private/tmp/recall-rehearsal")
    work.mkdir()
    r.build(work)
    r.run("swiftc", HERE / "Words.swift", "-o", work / "words", timeout=200)
    rig = r.Rig(work)
    rig.certificates()
    new = rig.make("new", r.NEW, signer="Two")
    olds = {"development": "One", "rc4": "none"}
    for name in names:
        try:
            if name == "fresh":
                shutil.copytree(new, r.APP, symlinks=True)
                r.run("open", r.APP)
                time.sleep(10)
                words = look(work)
                r.say("fresh", all=[t for _, _, t in words][:60], status=facts())
            else:
                person(rig, work, name, rig.make(name, r.OLD, signer=olds[name]), new)
        except (SystemExit, Exception) as error:
            r.say("broken", case=name, error=repr(error)[-900:], status=facts())
    r.stop()


if __name__ == "__main__":
    main(sys.argv[1:])
