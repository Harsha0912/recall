import base64, os, pathlib, plistlib, shutil, signal, subprocess, sys, time

HERE = pathlib.Path(__file__).resolve().parent
OPENING = 40
SECONDS = 60


def say(*parts):
    print(" ".join(map(str, parts)), flush=True)


def out(*command, limit=20):
    try:
        done = subprocess.run([str(one) for one in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit)
        return (done.stdout + done.stderr).strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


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


def silent_app(work):
    inside = work / "Silent.app/Contents"
    (inside / "MacOS").mkdir(parents=True)
    shutil.copy(work / "holes", inside / "MacOS/Silent")
    (inside / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "test.example.silent", "CFBundleName": "Silent", "CFBundleExecutable": "Silent", "CFBundlePackageType": "APPL"}))
    out("/usr/bin/codesign", "-f", "-s", "-", inside.parent)
    out("/usr/bin/open", "-n", "-g", "-a", inside.parent, "--args", "sit")
    until = time.time() + 15
    while time.time() < until:
        for line in out("/bin/ps", "-axo", "pid=,command=").splitlines():
            number, _, command = line.strip().partition(" ")
            if command.strip() == f"{inside}/MacOS/Silent sit":
                return int(number)
        time.sleep(0.3)
    say("NOT MEASURED, the silent test app did not open")
    raise SystemExit(5)


def main():
    if not all((os.environ.get("RECALL_CLOUD_JOB") == "1", os.environ.get("GITHUB_ACTIONS") == "true", os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted")):
        raise SystemExit("ONLY_FOR_GITHUBS_OWN_MACS")
    work, chrome = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    program = f"{chrome}/Contents/MacOS/Google Chrome"
    say("CHROME", out(program, "--version"))
    say(out(work / "holes", "tone", work / "tone.wav") or "TONE written")
    page, sound = work / "page.html", base64.b64encode((work / "tone.wav").read_bytes()).decode()
    page.write_text("""<!doctype html><meta charset="utf-8"><title>Tone</title><p>Tone<script type="text/plain" id="sound">""" + sound + """</script><script>
const context = new AudioContext()
const make = async () => {
  const bytes = Uint8Array.from(atob(document.getElementById("sound").textContent.trim()), one => one.charCodeAt(0))
  const source = context.createBufferSource()
  source.buffer = await context.decodeAudioData(bytes.buffer)
  source.loop = true
  source.connect(context.destination)
  source.start()
}
addEventListener("load", make)
</script>""")
    profile = work / "profile"
    options = [f"--user-data-dir={profile}", "--use-mock-keychain", "--password-store=basic", "--no-first-run", "--no-default-browser-check", "--autoplay-policy=no-user-gesture-required", "--disable-features=MediaRouter", "--disable-sync", "--disable-background-networking", "--disable-component-update", "--disable-extensions", "--host-resolver-rules=MAP * ~NOTFOUND", "--new-window", page.as_uri()]
    began = time.time()
    said = out("/usr/bin/open", "-n", "-a", chrome, "--args", *options, limit=OPENING)
    found = []
    while time.time() < began + OPENING:
        found = ours(program, profile)
        if found and not found[0][1].startswith("T"):
            break
        time.sleep(0.3)
    if len(found) != 1 or found[0][1].startswith("T"):
        say("NOT MEASURED, Chrome did not open | open said:", said[:200] or "nothing", "| programs", found)
        raise SystemExit(4)
    silent = silent_app(work)
    time.sleep(6)
    for way in ("beside", "alone"):
        say("TURN", "the whole Mac is recorded beside it" if way == "beside" else "nothing else is recorded")
        say(out(work / "holes", "measure", found[0][0], SECONDS, way, silent, limit=2 * SECONDS + 40))
    close(program, profile)


if __name__ == "__main__":
    main()
