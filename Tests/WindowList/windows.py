import http.server, json, os, pathlib, subprocess, sys, threading, time

work, parts = pathlib.Path(sys.argv[1]), dict(pair.split("=", 1) for pair in sys.argv[2:])
PROBE, end = str(work / "probe"), time.time() + float(os.environ.get("MINUTES", "15")) * 60
WORDS = {"outside": "mirotavel", "typed": "dundrimore", "tab": "quandorimel", "form": "zelquorim", "private": "parlogrive", "loading": "gravendile", "away": "folmarant", "minimized": "bolandrique", "hidden app": "wexlanther", "no title": "hesperdune", "front": "tarquelune", "beside": "carvenolis"}
MARKS = ("Private Browsing", "Incognito", "InPrivate", "(Private)")
SHOWN = ("id", "title", "accessibilityTitle", "onScreen", "accessibilityLists", "sameTitle", "samePlace", "minimized", "fullScreen", "document", "subrole", "captureLists", "publicAllSpaces", "spaces", "orderedIn", "width", "height", "alpha")
rows, processes, quiet = [], [], {"stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL}


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.path.strip("/")
        if name not in WORDS.values():
            return self.send_error(404)
        if name == WORDS["loading"]:
            time.sleep(12)
        form = "<label>Name <input id=p autofocus></label> <label>Password <input type=password></label>" if name == WORDS["form"] else ""
        title = "" if name == WORDS["no title"] else f"<title>Page {name}</title>"
        body = f"<!doctype html><meta charset=utf-8>{title}<p>Entry about {name}: the garden budget.</p>{form}".encode()
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except OSError:
            pass

    def log_message(self, *_):
        pass


def probe(*words, wait=20):
    try:
        return subprocess.run([PROBE, *map(str, words)], capture_output=True, text=True, timeout=wait).stdout.strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def latest(after):
    until = time.time() + 12
    while time.time() < until:
        for line in reversed((work / "watch.jsonl").read_text().splitlines()):
            try:
                found = json.loads(line)
            except ValueError:
                continue
            if found["at"] >= after:
                return found["windows"]
            break
        time.sleep(0.4)
    return None


def look(browser, step, wait=2.0):
    time.sleep(wait)
    windows = latest(time.time())
    if windows is None:
        print("NO LOOK", browser, "|", step, flush=True)
        return []
    rows.extend({"browser": browser, "step": step, **window} for window in windows)
    normal = [w for w in windows if w["width"] >= 100 and w["height"] >= 100 and 0 <= w["layer"] <= 3]
    print(f"LOOK {browser} | {step} | {len(normal)} normal of {len(windows)}", flush=True)
    for w in normal:
        print("   ", json.dumps({k: w[k] for k in SHOWN}), flush=True)
    return normal


def address(name):
    return f"http://127.0.0.1:{port}/{WORDS[name]}"


def find_safari():
    found = subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split()
    return int(found[0]) if found else 0


def start(browser, binary):
    if browser == "safari":
        subprocess.run(["/usr/bin/open", "-a", "Safari"])
    elif browser == "firefox":
        profile = work / "firefox-profile"
        profile.mkdir()
        wishes = {"browser.aboutwelcome.enabled": False, "browser.shell.checkDefaultBrowser": False, "datareporting.policy.dataSubmissionEnabled": False, "termsofuse.bypassNotification": True, "browser.preonboarding.enabled": False, "app.update.enabled": False}
        (profile / "user.js").write_text("".join(f"user_pref({json.dumps(k)}, {json.dumps(v)});\n" for k, v in wishes.items()))
        processes.append(subprocess.Popen([binary, "-profile", str(profile)], **quiet))
    else:
        processes.append(subprocess.Popen([binary, f"--user-data-dir={work / (browser + '-profile')}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic"], **quiet))
    time.sleep(7)
    pid = find_safari() if browser == "safari" else processes[-1].pid
    (work / "pids").write_text(str(pid))
    print("PROCESS", browser, pid, flush=True)
    return pid


def check(browser, name, good, title):
    print(f"CONTROL {'ok ' if good else 'BAD'} {browser} | {name} | {title}", flush=True)
    return good


def go(browser, pid, name, private=False, loads=True):
    probe("go", pid, address(name))
    time.sleep(3 if loads else 1)
    title = probe("title", pid)
    marked = not private or any(mark in title for mark in MARKS)
    return check(browser, name, marked and (WORDS[name] in title or not loads), title)


def new(browser, pid, private=False):
    probe("front", pid)
    code, held = (35, "command shift") if private and browser == "firefox" else (45, "command shift" if private else "command")
    probe("key", pid, code, held)
    time.sleep(2)


def close(pid):
    probe("front", pid)
    probe("key", pid, 13, "command")
    time.sleep(1)


def known(windows):
    return {w["id"] for w in windows if any(mark in w["title"] + w["accessibilityTitle"] for mark in MARKS)}


def where(browser, step, windows, private_ids):
    mine = [w for w in windows if w["id"] in private_ids]
    away = [w for w in mine if not w["onScreen"]]
    check(browser, f"{step}: private windows off screen", len(away) == len(private_ids), f"{len(away)} of {len(private_ids)}")
    for w in mine:
        print("    PRIVATE", w["id"], json.dumps({k: w[k] for k in ("title", "onScreen", "accessibilityLists", "publicAllSpaces", "spaces", "orderedIn", "minimized")}), flush=True)


def one(browser, binary):
    pid = start(browser, binary)
    if not pid:
        return check(browser, "started", False, "")
    probe("front", pid)
    go(browser, pid, "typed")
    new(browser, pid, private=True)
    go(browser, pid, "away", private=True)
    new(browser, pid, private=True)
    probe("go", pid, address("no title"))
    time.sleep(3)
    ids = known(look(browser, "two PRIVATE windows open"))
    check(browser, "two private windows", len(ids) == 2, str(len(ids)))
    new(browser, pid)
    go(browser, pid, "front")
    print("FULL SCREEN", probe("set", pid, "AXFullScreen", "true"), flush=True)
    where(browser, "other Space", look(browser, "PRIVATE on another Space", 4), ids)
    where(browser, "other Space later", look(browser, "PRIVATE on another Space, 10 seconds later", 9), ids)
    probe("set", pid, "AXFullScreen", "false")
    time.sleep(3)
    close(pid)
    look(browser, "back")
    probe("key", pid, 37, "command")
    probe("write", pid, "gar")
    look(browser, "typing an address, list open", 1)
    probe("key", pid, 53, "none")
    look(browser, "list closed", 2)
    print("MINIMIZED", probe("minimize", pid, "true"), flush=True)
    where(browser, "minimized", look(browser, "PRIVATE minimized", 3), ids)
    probe("minimize", pid, "false")
    time.sleep(2)
    probe("hide", pid)
    where(browser, "hidden app", look(browser, "PRIVATE in a hidden app", 3), ids)
    probe("unhide", pid)
    time.sleep(1)
    if time.time() < end:
        switch(True)
        probe("front", desk.pid)
        where(browser, "aside", look(browser, "PRIVATE set aside", 4), ids)
        probe("hide", pid)
        where(browser, "aside and hidden", look(browser, "PRIVATE set aside, app hidden", 3), ids)
        probe("unhide", pid)
        switch(False)


def switch(on):
    subprocess.run(["/usr/bin/defaults", "write", "com.apple.WindowManager", "GloballyEnabled", "-bool", "true" if on else "false"])
    time.sleep(3)


def table():
    print("\nNORMAL WINDOWS THAT ARE NOT ON SCREEN", flush=True)
    seen = {}
    for row in rows:
        if row["width"] < 100 or row["height"] < 100 or not 0 <= row["layer"] <= 3 or row["onScreen"]:
            continue
        name = row["title"] + row["accessibilityTitle"]
        kind = "private" if any(mark in name for mark in MARKS) or any(WORDS[n] in name for n in ("private", "loading", "away", "minimized", "hidden app", "no title")) else "other title" if name else "no title"
        facts = (row["browser"], kind, f"accessibility {row['accessibilityLists']}", f"all Spaces list {row['publicAllSpaces']}", f"Spaces {row['spaces']}", f"ordered in {row['orderedIn']}")
        seen.setdefault(facts, []).append(f"{row['id']} at {row['step']}")
    for facts, where in sorted(seen.items()):
        print(" | ".join(facts), "|", "; ".join(where[:8]), flush=True)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()
access = probe("access")
print("ACCESS", access, flush=True)
if access != "true true true":
    raise SystemExit("NO ACCESS, nothing was tried")
(work / "pids").write_text("")
watch = subprocess.Popen([PROBE, "watch", str(work / "pids")], stdout=open(work / "watch.jsonl", "w"))
desk = subprocess.Popen([PROBE, "stage"])
time.sleep(3)
code = 0
try:
    for browser, binary in parts.items():
        if time.time() > end - 100:
            print("NOT TRIED", browser, flush=True)
            continue
        began = time.time()
        try:
            one(browser, binary)
        except Exception as error:
            code = 1
            print("STOPPED", browser, repr(error), flush=True)
        if browser == "safari":
            subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
        elif processes:
            processes[-1].terminate()
        look(browser, "quit", 3)
        (work / "pids").write_text("")
        print("SECONDS", browser, round(time.time() - began), flush=True)
finally:
    for process in [*processes, desk, watch]:
        if process.poll() is None:
            process.kill()
table()
print("RAN WITH ERRORS" if code else "RAN TO THE END", flush=True)
sys.exit(code)
