import json
from pathlib import Path
import plistlib
import shutil
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rehearse as r

ID = "io.example.permission-rehearsal"
APP = Path("/Applications/Perm Rehearsal.app")
OUT = Path("/private/tmp/perm.json")
WORK = Path("/private/tmp/perm-work")
SOURCE = """import AppKit
import ApplicationServices
let action = CommandLine.arguments.dropFirst().first ?? "status"
var said = ""
if action == "reset" {
    let tool = Process()
    let pipe = Pipe()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
    tool.arguments = ["reset", CommandLine.arguments[2], Bundle.main.bundleIdentifier!]
    tool.standardOutput = pipe
    tool.standardError = pipe
    try tool.run()
    tool.waitUntilExit()
    said = "\\(tool.terminationStatus) " + String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}
if action == "ask" {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    Thread.sleep(forTimeInterval: 2)
}
let facts: [String: Any] = ["action": action, "accessibility": AXIsProcessTrusted(), "screen": CGPreflightScreenCaptureAccess(), "said": said]
try JSONSerialization.data(withJSONObject: facts).write(to: URL(fileURLWithPath: "/private/tmp/perm.json"))
"""


def make(name, identity):
    app = WORK / name / APP.name
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=ID, CFBundleExecutable="Perm", CFBundleName="Perm Rehearsal", CFBundlePackageType="APPL", CFBundleVersion="1", LSUIElement=True)))
    shutil.copy(WORK / "Perm", app / "Contents/MacOS/Perm")
    r.run("codesign", "--force", "--sign", identity, "--identifier", ID, app)
    return app


def install(app):
    if APP.exists():
        shutil.rmtree(APP)
    r.run("ditto", app, APP)


def act(*args):
    OUT.unlink(missing_ok=True)
    r.run("open", "-n", APP, "--args", *args)
    r.until(OUT.exists, 15)
    time.sleep(0.3)
    return json.loads(OUT.read_text()) if OUT.exists() else None


def look():
    shot = WORK / "screen.png"
    r.run("screencapture", "-x", shot, check=False)
    return [(float(a), float(b), c) for a, b, c in (w.split(" ", 2) for w in r.run(WORK / "words", shot, check=False).stdout.splitlines())]


def size():
    s = r.run("osascript", "-e", 'tell application "Finder" to get bounds of window of desktop').stdout.split(",")
    return int(s[2]), int(s[3])


def click(x, y):
    return r.run("osascript", "-e", 'tell application "System Events" to click at {%d, %d}' % (x, y), check=False, timeout=20).stderr.strip()


def switch():
    words = look()
    rows = [w for w in words if w[2].strip().startswith("Perm Rehearsal")]
    if not rows:
        return {"row": False, "words": [w[2] for w in words][:60]}
    box = r.run("osascript", "-e", 'tell application "System Events" to tell process "System Settings" to get {position, size} of window 1', check=False).stdout.split(",")
    x, y, w, h = [int(v) for v in box]
    wide, tall = size()
    error = click(x + w - 42, rows[-1][1] * tall)
    time.sleep(2)
    words = look()
    typed = any("password" in t.lower() for _, _, t in words)
    if typed:
        r.run("osascript", "-e", 'tell application "System Events" to keystroke "lume"', "-e", 'tell application "System Events" to key code 36', check=False)
        time.sleep(3)
    return {"row": True, "error": error, "askedPassword": typed, "words": [t for _, _, t in look()][-45:]}


def pane(name="Privacy_Accessibility"):
    r.run("killall", "System Settings", check=False)
    time.sleep(1)
    r.run("open", f"x-apple.systempreferences:com.apple.preference.security?{name}")
    time.sleep(5)


def main():
    r.guard()
    WORK.mkdir()
    r.say("mac", version=r.run("sw_vers", "-productVersion").stdout.strip(), sip=r.run("csrutil", "status").stdout.strip())
    (WORK / "Perm.swift").write_text(SOURCE)
    r.run("swiftc", "-o", WORK / "Perm", WORK / "Perm.swift", timeout=200)
    r.run("swiftc", "-o", WORK / "words", r.HERE / "Words.swift", timeout=200)
    rig = r.Rig(WORK)
    rig.certificates()
    one, two = make("one", rig.identities["One"]), make("two", rig.identities["Two"])
    install(one)
    r.say("first", asked=act("ask"))
    pane()
    r.say("grant", switch=switch(), now=act("status"))
    install(two)
    r.say("moved", now=act("status"))
    pane()
    r.say("off", switch=switch())
    r.say("on", switch=switch(), now=act("status"))
    r.say("reset", now=act("reset", "Accessibility"), screen=act("reset", "ScreenCapture"))
    r.say("again", asked=act("ask"))
    pane()
    r.say("once", switch=switch(), now=act("status"))
    r.run("sudo", "-n", "sysadminctl", "-addUser", "plainperson", "-password", "plainperson", check=False)
    plain = r.run("sudo", "-n", "-u", "plainperson", "tccutil", "reset", "Accessibility", ID, check=False)
    r.say("plain", code=plain.returncode, said=(plain.stdout + plain.stderr)[-300:], now=act("status"))


try:
    main()
except (SystemExit, Exception) as error:
    r.say("broken", error=repr(error)[-900:])
