import math, os, pathlib, re, signal, struct, subprocess, sys, time, wave

HERE = pathlib.Path(__file__).resolve().parent
LOUD, HEARD, SILENT = 0.05, 0.30, 0.03
OPENING = 40
ROUNDS = ["opened by macOS", "started by script", "opened by macOS", "started by script"]


def say(*parts):
    print(" ".join(map(str, parts)), flush=True)


def out(*command, limit=20):
    try:
        done = subprocess.run([str(one) for one in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def judge(text):
    """heard, silent, between or not measured. The limits were set before the first run."""
    found = re.search(r"only the app: peak ([0-9.]+) .*?whole Mac: peak ([0-9.]+) ", text)
    if not found or "app in macOS's list []" in text:
        return "not measured"
    alone, whole = map(float, found.groups())
    if whole < LOUD:
        return "not measured"
    share = alone / whole
    return "heard" if share >= HEARD else "silent" if share < SILENT else "between"


def conclusion(answers):
    opened = {answer for way, answer in answers if way == "opened by macOS"}
    script = {answer for way, answer in answers if way == "started by script"}
    if opened == {"heard"} and script == {"silent"}:
        return "THE START DECIDES: only Chrome is heard if macOS opened it"
    if opened == {"silent"} and script == {"silent"}:
        return "NOT THE START: silent both ways"
    if opened == {"heard"} and script == {"heard"}:
        return "HEARD BOTH WAYS: the options or the page of the earlier tries matter, not the start"
    return "NO ANSWER: " + ", ".join(f"{way} {answer}" for way, answer in answers)


def tone(path):
    with wave.open(str(path), "wb") as file:
        file.setparams((1, 2, 48000, 0, "NONE", ""))
        file.writeframes(b"".join(struct.pack("<h", round(9000 * math.sin(2 * math.pi * 211 * n / 48000))) for n in range(480000)))


def ours(program, profile):
    found = []
    for line in out("/bin/ps", "-axo", "pid=,state=,command=").splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[2].startswith(program + " ") and f"--user-data-dir={profile} " in parts[2]:
            found.append((int(parts[0]), parts[1]))
    return found


def close(program, profile):
    for order, longest in ((signal.SIGTERM, 8), (signal.SIGKILL, 5)):
        for pid, _ in ours(program, profile):
            try:
                os.kill(pid, order)
            except ProcessLookupError:
                pass
        until = time.time() + longest
        while ours(program, profile) and time.time() < until:
            time.sleep(0.3)


def main():
    if not all((os.environ.get("RECALL_CLOUD_JOB") == "1", os.environ.get("GITHUB_ACTIONS") == "true", os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted")):
        raise SystemExit("ONLY_FOR_GITHUBS_OWN_MACS")
    work, chrome = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    program = f"{chrome}/Contents/MacOS/Google Chrome"
    say("CHROME", out(program, "--version"), "| macOS would open it:", out("/usr/sbin/spctl", "--assess", "--type", "execute", "-v", chrome, limit=60)[-120:])
    say(out(work / "hands", "devices"))
    tone(work / "tone.wav")
    page = work / "page.html"
    page.write_text('<!doctype html><meta charset="utf-8"><title>Tone</title><p>Tone<audio src="tone.wav" autoplay loop></audio>')
    answers = []
    for turn, way in enumerate(ROUNDS, 1):
        profile = work / f"profile-{turn}"
        options = [f"--user-data-dir={profile}", "--use-mock-keychain", "--password-store=basic", "--no-first-run", "--no-default-browser-check", "--autoplay-policy=no-user-gesture-required", "--disable-features=MediaRouter", "--disable-sync", "--disable-background-networking", "--disable-component-update", "--disable-extensions", "--host-resolver-rules=MAP * ~NOTFOUND", "--new-window", page.as_uri()]
        began, said, child = time.time(), "", None
        if way == "opened by macOS":
            said = out("/usr/bin/open", "-n", "-a", chrome, "--args", *options, limit=OPENING)
        else:
            child = subprocess.Popen([program, *options], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        found = []
        while time.time() < began + OPENING:
            found = ours(program, profile)
            if found and not found[0][1].startswith("T"):
                break
            time.sleep(0.3)
        ready = len(found) == 1 and not found[0][1].startswith("T")
        answer = "not measured"
        if ready:
            time.sleep(6)
            text = out(work / "hands", "capture", found[0][0], 4, limit=45)
            answer = judge(text)
            say(f"ROUND {turn} {way} |", out(work / "hands", "owners").replace("\n", " ; "))
            say(f"ROUND {turn} {way} |", text.replace("\n", " | "))
        else:
            say(f"ROUND {turn} {way} | did not open in {OPENING} s | open said:", said[:200] or "nothing", "| programs", found, "|", out(work / "hands", "windows")[:600])
        say(f"ROUND {turn} {way} | ONLY CHROME IS: {answer}")
        answers.append((way, answer))
        close(program, profile)
        if child:
            try:
                child.wait(5)
            except subprocess.TimeoutExpired:
                pass
        time.sleep(3)
    say("ANSWER", out("/usr/bin/sw_vers", "-productVersion"), "|", conclusion(answers))


if __name__ == "__main__":
    main()
