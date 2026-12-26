"""Which way lets the recall tool of a version built here read what the test copy saved. Only made-up keys, only on GitHub's own Macs."""
import json, os, pathlib, re, secrets, signal, subprocess, sys, time

work = pathlib.Path(sys.argv[1])
APP = work / "app/Recall.app/Contents/MacOS"
CHAIN, WORD = work / "test.keychain-db", secrets.token_hex(12)


def out(*command, limit=30, **more):
    try:
        done = subprocess.run([str(one) for one in command], stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=limit, **more)
        return f"{(done.stdout + done.stderr).strip()} [{done.returncode}]"
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def say(*parts):
    print(*parts, flush=True)


def mark(file):
    return re.search(r"^CDHash=([0-9a-f]{40})", out("/usr/bin/codesign", "-dvvv", file), re.M)[1]


def windows():
    return out(work / "hands", "questions").split("\n")[0][:300]


def keys_beforehand(service, anyone):
    """The two keys Recall would make itself, made by the test, for Recall and its tool only, in a keychain of the test's own."""
    if not CHAIN.exists():
        say("KEYCHAIN", out("/usr/bin/security", "create-keychain", "-p", WORD, CHAIN), out("/usr/bin/security", "set-keychain-settings", CHAIN), out("/usr/bin/security", "unlock-keychain", "-p", WORD, CHAIN))
        usual = re.findall(r'"([^"]+)"', out("/usr/bin/security", "list-keychains", "-d", "user"))
        say("SEARCHED", out("/usr/bin/security", "list-keychains", "-d", "user", "-s", *usual, CHAIN))
    may = "apple-tool:,apple:,unsigned:," + ",".join(f"cdhash:{mark(APP / name)}" for name in ("RecallApp", "recall"))
    who = ["-A"] if anyone else [part for name in (APP / "RecallApp", APP / "recall", "/usr/bin/security") for part in ("-T", name)]
    for account in ("database-key", "media-key"):
        say("KEY", account, out("/usr/bin/security", "add-generic-password", "-s", service, "-a", account, "-X", secrets.token_hex(32), *who, CHAIN))
        said = out("/usr/bin/security", "set-generic-password-partition-list", "-S", may, "-s", service, "-a", account, "-k", WORD, CHAIN)
        say("LIST", account, "ended with", said[-4:])


def way(name, prepare):
    service, data, folder = f"test.example.clip-key.{name}", work / f"data-{name}", work / f"models-{name}"
    say(f"WAY {name}")
    prepare(service)
    data.mkdir(mode=0o700)
    for file, content in (
        ("lock-check.json", {"build": out("/usr/sbin/sysctl", "-n", "kern.osversion").split(" ")[0], "learnedAt": "2026-12-26T00:00:00Z"}),
        ("config.json", {"server": {"enabled": True, "port": 48774}}),
        ("onboarding.json", {"skipped": [], "isRelease": True}),
        ("control.json", {"paused": False, "callMode": False, "visualRecordEnabled": False}),
    ):
        (data / file).write_text(json.dumps(content))
        (data / file).chmod(0o600)
    environment = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(folder), RECALL_KEYCHAIN_SERVICE=service)
    recall = subprocess.Popen([str(APP / "RecallApp")], env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    time.sleep(10)
    for title in ("Start recording", "Done"):
        out(work / "hands", "press", recall.pid, title)
        time.sleep(3)
    status, until = {}, time.time() + 60
    while time.time() < until and recall.poll() is None:
        try:
            status = json.loads((data / "app-status.json").read_text())
        except (OSError, ValueError):
            pass
        if status.get("state") == "recording":
            break
        time.sleep(1)
    say(f"  APP {name}", "runs" if recall.poll() is None else f"ended {recall.returncode}", "| state", status.get("state"), "|", str(status.get("message"))[:200], "|", [line.replace(chr(10), " ")[:120] for line in status.get("sources") or []][:4], "| files", sorted(one.name for one in data.iterdir())[:14])
    say(f"  {windows()}")
    began = time.time()
    asked = subprocess.Popen([str(APP / "recall"), "audio", "export", "1", "--out", str(work / f"{name}.m4a")], env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        answer = asked.communicate(timeout=25)[0].strip().replace("\n", " ")[:300]
    except subprocess.TimeoutExpired:
        answer = "TIMED OUT | " + windows()
        asked.kill()
        asked.communicate()
    say(f"  TOOL {name} after {time.time() - began:.1f} s:", answer)
    good = status.get("state") == "recording" and ("no audio clip with id 1" in answer or "Wrote " in answer)
    say(f"RESULT {name}", "GOOD, Recall records and its tool opens the history" if good else "NOT GOOD")
    if recall.poll() is None:
        os.killpg(recall.pid, signal.SIGTERM)
        try:
            recall.wait(20)
        except subprocess.TimeoutExpired:
            os.killpg(recall.pid, signal.SIGKILL)
    subprocess.run(["/usr/bin/pkill", "SecurityAgent"], capture_output=True)
    time.sleep(3)
    return good


say("MARKS app", mark(APP / "RecallApp"), "tool", mark(APP / "recall"))
ways = [("as-now", lambda service: None), ("for-both", lambda service: keys_beforehand(service, False)), ("for-anyone", lambda service: keys_beforehand(service, True))]
worked = {}
for name, prepare in ways:
    try:
        worked[name] = way(name, prepare)
    except Exception as error:
        say(f"RESULT {name} BROKE", type(error).__name__, str(error)[:300])
say("DONE", worked)
sys.exit(0 if worked.get("for-both") or worked.get("for-anyone") else 1)
