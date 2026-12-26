import ctypes, getpass, os, pathlib, struct, subprocess, sys, tempfile, time

wanted = {"RECALL_CLOUD_JOB": "1", "GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted"}
if any(os.environ.get(name) != value for name, value in wanted.items()) or getpass.getuser() != "runner" or os.getuid() == 0:
    raise SystemExit("Only for GitHub's Macs.")
PASSED, FAILED, NO_SOUND = 0, 1, 3
SAFARI = "/Safari.app/Contents/MacOS/Safari"
audio = ctypes.CDLL("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")


class Address(ctypes.Structure):
    _fields_ = [("selector", ctypes.c_uint32), ("scope", ctypes.c_uint32), ("element", ctypes.c_uint32)]


def code(text):
    return struct.unpack(">I", text.encode())[0]


def numbers(item, selector):
    address, size = Address(code(selector), code("glob"), 0), ctypes.c_uint32()
    if audio.AudioObjectGetPropertyDataSize(ctypes.c_uint32(item), ctypes.byref(address), 0, None, ctypes.byref(size)) != 0:
        return []
    values = (ctypes.c_uint32 * (size.value // 4))()
    if audio.AudioObjectGetPropertyData(ctypes.c_uint32(item), ctypes.byref(address), 0, None, ctypes.byref(size), ctypes.byref(values)) != 0:
        return []
    return list(values)[: size.value // 4]


def playing():
    return {pid for item in numbers(1, "prs#") if numbers(item, "piro") == [1] for pid in numbers(item, "ppid")}


def out(*args):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60).stdout.strip()


def path(pid):
    return out("/bin/ps", "-o", "comm=", "-p", str(pid))


ask = getattr(ctypes.CDLL(None), "responsibility_get_pid_responsible_for_pid", None)
if ask is None:
    print("FAILED no such function")
    sys.exit(FAILED)
ask.argtypes, ask.restype = [ctypes.c_int], ctypes.c_int
hands = sys.argv[1]
work = pathlib.Path(tempfile.mkdtemp())
subprocess.run(["/usr/bin/say", "-o", str(work / "voice.aiff"), "This is a made up sound for one small check. " * 20], check=True, timeout=60)
subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@48000", str(work / "voice.aiff"), str(work / "voice.wav")], check=True, timeout=60)
(work / "page.html").write_text("<!doctype html><title>Made-up page</title><audio id=a loop src=voice.wav></audio><button onclick=\"document.getElementById('a').play()\">Play made-up sound</button>")
before = playing()
subprocess.run(["/usr/bin/open", "-a", "Safari", str(work / "page.html")], check=True, timeout=60)
print("MACOS", out("/usr/bin/sw_vers", "-productVersion"))
pressed, found = False, {}
for _ in range(40):
    time.sleep(1)
    safari = next((line.split(None, 1)[0] for line in out("/bin/ps", "-axo", "pid=,comm=").splitlines() if line.strip().endswith(SAFARI)), None)
    if safari and not pressed:
        answer = out(hands, "press", safari, "Play made-up sound")
        pressed = answer.startswith("PRESSED") and answer.endswith(" 0")
        print("BUTTON", answer[:120])
    for pid in playing() - before:
        if path(pid).endswith("com.apple.WebKit.GPU"):
            owner = ask(pid)
            found[pid] = (owner, path(owner))
    if found:
        break
for pid, (owner, name) in sorted(found.items()):
    print("PLAYING WEBKIT PROCESS", pid, "WORKS FOR", owner, name)
if not found:
    print("NO SOUND PLAYED, says nothing about the owner | button pressed", pressed)
    sys.exit(NO_SOUND)
good = all(name.endswith(SAFARI) for _, name in found.values())
print("PASSED" if good else "FAILED", "playing processes", len(found), "| all name Safari", good)
sys.exit(PASSED if good else FAILED)
