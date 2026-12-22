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
if let answer = PermissionEntry.runCheckIfNeeded() {
    print(answer)
    exit(EXIT_SUCCESS)
}
let action = CommandLine.arguments.dropFirst().first ?? "status"
func answer(_ action: String, _ outcome: String) throws {
    let report = Permissions.current()
    let facts = ["action": action, "outcome": outcome, "accessibility": report.accessibility.rawValue, "screen": report.screenRecording.rawValue]
    try JSONSerialization.data(withJSONObject: facts).write(to: URL(fileURLWithPath: "/private/tmp/perm.json"), options: .atomic)
}
switch action {
case "ask":
    _ = await Permissions.request(.accessibility)
    try await Task.sleep(for: .seconds(2))
    try answer(action, "")
case "askscreen":
    _ = await Permissions.request(.screenRecording)
    try await Task.sleep(for: .seconds(2))
    try answer(action, "")
case "clear":
    let permission = Permission(rawValue: CommandLine.arguments[2])!
    try answer(action, String(describing: PermissionEntry.live.clear(permission)))
case "stay":
    let order = URL(fileURLWithPath: "/private/tmp/perm-order")
    _ = Permissions.current()
    try Data().write(to: URL(fileURLWithPath: "/private/tmp/perm-ready"))
    let end = Date().addingTimeInterval(200)
    while Date() < end {
        if let text = try? String(contentsOf: order, encoding: .utf8), let permission = Permission(rawValue: text) {
            try? FileManager.default.removeItem(at: order)
            try answer("clear while running", String(describing: PermissionEntry.live.clear(permission)))
        }
        try await Task.sleep(for: .seconds(0.3))
    }
default:
    try answer(action, "")
}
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


def press(*names):
    wide, tall = size()
    for x, y, text in look():
        if text.strip() in names:
            return text, click(x * wide, y * tall)
    return None


def grant(name):
    key = "screen" if name == "Privacy_ScreenCapture" else "accessibility"
    tries = []
    for _ in range(3):
        asked = act("askscreen" if key == "screen" else "ask")
        press("Open System Settings", "Deny")
        pane(name)
        done = switch()
        later = press("Later")
        time.sleep(2)
        fresh = act("status")
        tries.append(dict(row=done.get("row"), password=done.get("askedPassword"), later=bool(later), fresh=fresh[key]))
        if fresh[key] == "granted":
            break
    return tries


CHECKS = []


def watch(label, permission, clear):
    key = "screen" if permission == "screenRecording" else "accessibility"
    before, did, after = act("status"), clear(permission), act("status")
    kept = before[key] != "granted" or after[key] == "granted"
    other = "accessibility" if key == "screen" else "screen"
    kept = kept and (before[other] != "granted" or after[other] == "granted")
    CHECKS.append(kept)
    return dict(before=before[key], outcome=did["outcome"], after=after[key], kept=kept)


def both(label, clear):
    r.say(label, accessibility=watch(label, "accessibility", clear), screen=watch(label, "screenRecording", clear))


def opened(permission):
    return act("clear", permission)


def running(permission):
    OUT.unlink(missing_ok=True)
    Path("/private/tmp/perm-order").write_text(permission)
    r.until(OUT.exists, 20)
    return json.loads(OUT.read_text()) if OUT.exists() else None


def stay():
    r.run("open", "-n", APP, "--args", "stay")
    r.until(Path("/private/tmp/perm-ready").exists, 15)


def main():
    r.guard()
    WORK.mkdir()
    (WORK / "main.swift").write_text(SOURCE)
    here = r.HERE / "entry"
    r.run("swiftc", "-swift-version", "6", "-target", "arm64-apple-macos14.0", "-o", WORK / "Perm", WORK / "main.swift", here / "PermissionEntry.swift", here / "Permissions.swift", here / "Release.swift", timeout=300)
    r.run("swiftc", "-o", WORK / "words", r.HERE / "Words.swift", timeout=200)
    rig = r.Rig(WORK)
    rig.certificates()
    one, two = make("one", rig.identities["One"]), make("two", rig.identities["Two"])
    install(one)
    both("new", opened)
    stay()
    r.say("grant", accessibility=grant("Privacy_Accessibility"), screen=grant("Privacy_ScreenCapture"))
    both("workingWhileRunning", running)
    r.run("pkill", "-x", "Perm", check=False)
    time.sleep(1)
    both("workingAfterReopen", opened)
    install(two)
    r.run(APP / "Contents/MacOS/Perm", "clear", "accessibility", check=False)
    r.say("refusedFromATool", now=json.loads(OUT.read_text()), unsigned=act("clear", "accessibility", "unsigned"), testCopy=act("clear", "accessibility", "testcopy"))
    stay()
    r.say("refusedWithASecondCopy", now=act("clear", "accessibility"))
    r.run("pkill", "-x", "Perm", check=False)
    time.sleep(1)
    both("moved", opened)
    r.say("again", accessibility=grant("Privacy_Accessibility"), screen=grant("Privacy_ScreenCapture"))
    both("keptAfterwards", opened)
    r.say("verdict", checks=len(CHECKS), keptEveryWorkingPermission=all(CHECKS))


try:
    main()
except (SystemExit, Exception) as error:
    r.say("broken", error=repr(error)[-1500:])
