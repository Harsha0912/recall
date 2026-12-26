import getpass, math, os, pathlib, plistlib, shutil, struct, subprocess, sys, time, wave

wanted = {"RECALL_CLOUD_JOB": "1", "GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted"}
if any(os.environ.get(name) != value for name, value in wanted.items()) or getpass.getuser() != "runner" or os.getuid() == 0:
    raise SystemExit("Only for GitHub's Macs.")
work, label = pathlib.Path(sys.argv[1]), sys.argv[2]
hands, TONE = str(work / "hands"), 523
BROWSERS = {
    "Ordinary app": "ordinary",
    "Chrome": "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "Edge": "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "Safari": "Safari",
}


def out(*args, seconds=70):
    try:
        done = subprocess.run([str(a) for a in args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=seconds)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired as late:
        return f"NO ANSWER after {seconds} s: {(late.stdout or b'').decode(errors='replace').strip()}"


def show(title, text):
    for line in text.splitlines() or ["(nothing)"]:
        print(f"{label} | {title} | {line[:600]}", flush=True)


def bundle(name, sentence):
    app = work / f"{name}.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    shutil.copy(work / "tap", app / "Contents/MacOS/tap")
    info = {"CFBundleIdentifier": f"test.example.{name}", "CFBundleName": name, "CFBundleExecutable": "tap", "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSUIElement": True}
    if sentence:
        info["NSAudioCaptureUsageDescription"] = "This made-up app records a made-up tone."
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    show("sign", out("/usr/bin/codesign", "--force", "--sign", "-", app) or "signed")
    return app


def permissions(when):
    query = "select service, client, auth_value from access where service in ('kTCCServiceAudioCapture','kTCCServiceScreenCapture') order by 1, 2"
    for name, place, ahead in (("whole Mac", "/Library/Application Support/com.apple.TCC/TCC.db", ["/usr/bin/sudo", "-n"]), ("this account", str(pathlib.Path.home() / "Library/Application Support/com.apple.TCC/TCC.db"), [])):
        show(f"permissions {when}, {name}", out(*ahead, "/usr/bin/sqlite3", "-readonly", place, query) or "none")


def safari():
    lines = out("/bin/ps", "-axo", "pid=,comm=").splitlines()
    return next((int(line.split(None, 1)[0]) for line in lines if line.strip().endswith("/Safari.app/Contents/MacOS/Safari")), None)


def start(name):
    page = work / "page.html"
    if name == "Ordinary app":
        program = subprocess.Popen([hands, "app"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True)
        time.sleep(3)
        program.stdin.write(f"say {work / 'tone.wav'}\n")
        program.stdin.flush()
        return program.pid, program
    if name == "Safari":
        if safari():
            return None, None
        out("/usr/bin/open", "-a", "Safari", page)
        for _ in range(30):
            time.sleep(1)
            pid = safari()
            if pid and out(hands, "press", pid, "Play made-up sound").endswith(" 0"):
                return pid, None
        return safari(), None
    if not pathlib.Path(BROWSERS[name]).exists():
        return None, None
    program = subprocess.Popen(
        [BROWSERS[name], f"--user-data-dir={work / name}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--autoplay-policy=no-user-gesture-required", page.as_uri()],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return program.pid, program


def end(pid, program):
    if program:
        program.terminate()
        try:
            program.wait(15)
        except subprocess.TimeoutExpired:
            program.kill()
    elif pid and safari() == pid:
        out("/bin/kill", pid)
    time.sleep(3)


def asks():
    text = out(work / "tap", "questions")
    show("on screen", text)
    return "QUESTION none" not in text


def by_itself(app, pid):
    log = work / f"{app.stem}.log"
    log.write_text("")
    show("opened by itself", out("/usr/bin/open", "-n", "-g", "--stdout", log, "--stderr", log, app, "--args", "measure", pid, 8, TONE, "github-mac") or "opened")
    asked = False
    for second in range(1, 50):
        time.sleep(1)
        if second in (3, 6, 12, 25):
            print(f"{label} | after {second} s", flush=True)
            asked = asks() or asked
        if any(word in log.read_text() for word in ("closed", "GAVE UP", "NOTHING PLAYS")):
            break
    show("opened by itself", log.read_text())
    return asked


with wave.open(str(work / "tone.wav"), "wb") as sound:
    sound.setnchannels(1)
    sound.setsampwidth(2)
    sound.setframerate(48000)
    sound.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(2 * math.pi * TONE * n / 48000))) for n in range(48000 * 40)))
(work / "page.html").write_text('<!doctype html><title>Made-up tone</title><audio id=a autoplay loop src=tone.wav></audio><button onclick="document.getElementById(\'a\').play()">Play made-up sound</button>')
with_sentence, without = bundle("tap-with-sentence", True), bundle("tap-without-sentence", False)
permissions("before")
show("before", out(work / "tap", "questions"))
heard, asked = {}, False


def ready(name):
    pid, program = start(name)
    if not pid:
        show(name, "NOT TRIED, it isn't there or it was already open")
        return None, None
    for _ in range(40):
        if "PLAYS 0" not in out(work / "tap", "who", pid):
            show(name, "plays True")
            time.sleep(2)
            return pid, program
        time.sleep(1)
    show(name, "plays False")
    end(pid, program)
    return None, None


for name in BROWSERS:
    pid, program = ready(name)
    if not pid:
        continue
    try:
        old_way = subprocess.Popen([hands, "capture", str(pid), "6"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        text = out(with_sentence / "Contents/MacOS/tap", "measure", pid, 6, TONE, "github-mac")
        show(f"{name}, tap", text)
        try:
            show(f"{name}, old way", old_way.communicate(timeout=40)[0].strip())
        except subprocess.TimeoutExpired:
            old_way.kill()
            show(f"{name}, old way", "no answer")
        heard[name] = "RESULT HEARD" in text
        asked = asks()
    finally:
        end(pid, program)
    if asked:
        show("STOP", "macOS asks something, nobody clicks it")
        break
if not asked:
    pid, program = ready("Chrome")
    if pid:
        try:
            show("Chrome, tap, no sentence", out(without / "Contents/MacOS/tap", "measure", pid, 5, TONE, "github-mac"))
            asked = asks() or by_itself(without, pid) or by_itself(with_sentence, pid)
        finally:
            end(pid, program)
permissions("after")
print(f"{label} | SUMMARY | " + ", ".join(f"{name} {'heard' if heard.get(name) else 'NOT heard' if name in heard else 'not tried'}" for name in BROWSERS), flush=True)
