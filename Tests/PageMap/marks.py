import http.server, json, pathlib, subprocess, sys, threading, time, urllib.parse

work, browser, binary = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2], sys.argv[3]
WANTED = {
    "quiet": ("Song", ""), "sound": ("Song", "sound()"), "muted": ("Song", "sound()"),
    "camera": ("Song", "media({video:true})"), "microphone": ("Song", "media({audio:true})"), "call": ("Song", "media({video:true,audio:true});sound()"),
    "share-tab": ("Song", "share({preferCurrentTab:true})"), "share-screen": ("Song", "share({video:{displaySurface:'monitor'}})"),
    "picture-in-picture": ("Song", "film()"), "own-mark-end": ("Song \U0001F50A", ""), "own-mark-end-sound": ("Song \U0001F50A", "sound()"),
    "own-mark-start": ("\U0001F50A Song", ""), "own-mark-start-sound": ("\U0001F50A Song", "sound()"), "starts-stops": ("Song", "setInterval(()=>{on?hush():sound();on=!on},8000)"),
}
SCRIPT = """
let on=false,ctx,osc;const say=w=>fetch('/did?'+encodeURIComponent(w));
function sound(){ctx=new AudioContext();osc=ctx.createOscillator();osc.connect(ctx.destination);osc.start();ctx.resume().then(()=>say('sound '+ctx.state))}
function hush(){ctx.close();say('hush')}
function media(w){navigator.mediaDevices.getUserMedia(w).then(s=>{window.s=s;say('media '+s.getTracks().map(t=>t.kind))},e=>say('media '+e.name))}
function share(w){navigator.mediaDevices.getDisplayMedia(w).then(s=>{window.s=s;say('share '+s.getTracks().map(t=>t.kind+' '+t.label.slice(0,12)))},e=>say('share '+e.name))}
function film(){const c=document.createElement('canvas');c.width=320;c.height=200;const x=c.getContext('2d');let n=0;setInterval(()=>{x.fillStyle=['red','blue'][n++%2];x.fillRect(0,0,320,200)},200);
const v=document.createElement('video');v.muted=true;v.srcObject=c.captureStream();document.body.append(v);v.play();document.onclick=()=>v.requestPictureInPicture().then(()=>say('pip'),e=>say('pip '+e.name))}
"""
did = []


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path, _, query = self.path.partition("?")
        if path == "/did":
            did.append(urllib.parse.unquote(query))
            self.send_response(204)
            return self.end_headers()
        name = path.strip("/")
        if name not in WANTED:
            return self.send_error(404)
        title, run = WANTED[name]
        start = f"document.onclick=()=>{{{run}}}" if browser == "safari" and run and run != "film()" else run
        body = f"<!doctype html><meta charset=utf-8><title>{title}</title><body style='height:600px'><p>A made-up page about the garden.</p><script>{SCRIPT}{start}</script>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def tool(name, pid, *words):
    try:
        return subprocess.run([str(work / "tool"), name, str(pid), *map(str, words)], capture_output=True, text=True, timeout=60).stdout.strip()
    except subprocess.TimeoutExpired:
        return ""


def same(one, other):
    return len(one) == len(other) == 4 and all(abs(a - b) <= 2 for a, b in zip(one, other))


def agrees(spoken, listed):
    return bool(listed) and (spoken == listed or any(spoken.startswith(listed + s) for s in (" - ", " \u2014 ", " \u2013 ")))


def look(state, pid, seen):
    for _ in range(6 if state != "starts-stops" else 40):
        got = json.loads(tool("titles", pid) or "{}")
        for row in got.get("list", []):
            if row["layer"] != 0 or min(row["frame"][2:]) < 100:
                continue
            spoken = [a["title"] for a in got["accessibility"] if same(a["frame"], row["frame"])]
            plain = row["title"][:-2] if row["title"][-2:] in (" \U0001F50A", " \U0001F507") else None
            before = any(agrees(s, row["title"]) for s in spoken)
            after = before or bool(plain) and any(agrees(s, plain) for s in spoken)
            line = json.dumps([row["title"], spoken, "matches" if before else "FAILS", "matches" if after else "FAILS"], ensure_ascii=False)
            if not seen or seen[-1][1] != line:
                seen.append([round(time.time(), 1), line])
        time.sleep(1.5 if state != "starts-stops" else 0.7)


def one(state, page=None, second=None, switches=(), sound_blocked=False):
    did.clear()
    seen = []
    address = f"http://127.0.0.1:{web}/{page or state}"
    if browser == "safari":
        subprocess.run(["/usr/bin/open", "-a", "Safari", address], check=True)
        time.sleep(7)
        pid = int((subprocess.run(["/usr/bin/pgrep", "-x", "Safari"], capture_output=True, text=True).stdout.split() or ["0"])[0])
        tool("front", pid)
        tool("click", pid, 640, 520)
        time.sleep(3)
        look(state, pid, seen)
        subprocess.run(["/usr/bin/pkill", "-x", "Safari"])
        time.sleep(3)
    else:
        profile = work / f"profile-{state}"
        (profile / "Default").mkdir(parents=True)
        if sound_blocked:
            (profile / "Default/Preferences").write_text(json.dumps({"profile": {"default_content_setting_values": {"sound": 2}}}))
        common = [binary, f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", "--autoplay-policy=no-user-gesture-required",
                  "--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream", "--auto-accept-this-tab-capture", *switches]
        target = [f"--app={address}"] if "--as-app" in switches else [address]
        process = subprocess.Popen(common + target, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(8)
        if second:
            subprocess.Popen([*common, f"http://127.0.0.1:{web}/{second}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            time.sleep(4)
        tool("front", process.pid)
        if (page or state) == "picture-in-picture":
            tool("click", process.pid, 640, 520)
            time.sleep(2)
        look(state, process.pid, seen)
        process.terminate()
        try:
            process.wait(10)
        except subprocess.TimeoutExpired:
            process.kill()
        time.sleep(2)
    print("STATE", state, "| page said", sorted(set(did)), flush=True)
    for at, line in seen:
        print("   TITLES", at, line, flush=True)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
web = server.server_address[1]
if browser == "safari":
    for state in ("quiet", "sound", "own-mark-end", "starts-stops"):
        one(state)
else:
    for state in WANTED:
        one(state, sound_blocked=state == "muted")
    one("sound-behind", page="sound", second="quiet")
    one("camera-behind", page="camera", second="quiet")
    one("muted-behind", page="muted", second="quiet", sound_blocked=True)
    one("app-window-sound", page="sound", switches=("--as-app",))
    one("private-sound", page="sound", switches=("--inprivate" if browser == "edge" else "--incognito",))
    for language in ("de", "fr", "es", "ja", "zh-Hans"):
        for page in ("sound", "camera", "quiet"):
            one(f"{language}-{page}", page=page, switches=("-AppleLanguages", f"({language})"))
        one(f"{language}-sound-behind", page="sound", second="quiet", switches=("-AppleLanguages", f"({language})"))
print("MARKS DONE", flush=True)
