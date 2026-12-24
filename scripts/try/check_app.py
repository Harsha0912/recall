"""Reads a finished Recall.app without opening it: does everything it needs exist on macOS 14 and 15, and is it the kind of build we tested?
usage: python3 -I check_app.py <path to Recall.app>"""
import glob, os, re, subprocess, sys

APP = sys.argv[1].rstrip("/")
SDKS = sorted(glob.glob("/Library/Developer/CommandLineTools/SDKs/MacOSX1[45].[0-9]*.sdk"))
LIST = re.compile(r"(symbols|weak-symbols|objc-classes|objc-eh-types|objc-ivars|thread-local-symbols):\s*\[(.*?)\]", re.S)
PREFIX = {"objc-classes": ("_OBJC_CLASS_$_", "_OBJC_METACLASS_$_"), "objc-eh-types": ("_OBJC_EHTYPE_$_",), "objc-ivars": ("_OBJC_IVAR_$_",)}
bad = 0


def run(*args):
    return subprocess.run(args, capture_output=True, text=True).stdout


def offered(sdk):
    names, libraries = set(), set()
    for top in ("System/Library/Frameworks", "System/Library/PrivateFrameworks", "usr/lib", "System/Cryptexes/OS/System/Library/Frameworks"):
        for folder, _, files in os.walk(os.path.join(sdk, top)):
            for file in files:
                if not file.endswith(".tbd"):
                    continue
                text = open(os.path.join(folder, file), errors="ignore").read()
                libraries.update(x.strip() for x in re.findall(r"install-name:\s*'?([^'\n]+)", text))
                for kind, body in LIST.findall(text):
                    for quoted in re.findall(r"'([^']*)'|\"([^\"]*)\"|([^\s,'\"]+)", body):
                        name = "".join(quoted)
                        names.update(p + name for p in PREFIX.get(kind, ("",)))
    return names, libraries


frameworks = APP + "/Contents/Frameworks"
inside = {os.path.basename(p) for p in glob.glob(frameworks + "/*.dylib")} | {os.path.basename(p)[:-10] for p in glob.glob(frameworks + "/*.framework")}
programs = [APP + "/Contents/MacOS/" + n for n in ("RecallApp", "recall")]
known = {os.path.basename(s): offered(s) for s in SDKS}
if not known:
    sys.exit("No macOS 14 or 15 SDK on this Mac: nothing checked")
for program in programs:
    name = os.path.basename(program)
    stamp = dict(re.findall(r"(minos|sdk) (\S+)", run("vtool", "-show-build", program)))
    good = stamp == {"minos": "14.0", "sdk": "14.0"}
    bad += not good
    print(("ok   " if good else "STOP ") + f"{name}: oldest macOS {stamp.get('minos')}, SDK number {stamp.get('sdk')} (the tested builds say 14.0 and 14.0)")
    libraries = re.findall(r"^\t(\S+) \((.*)\)$", run("otool", "-L", program), re.M)
    needs = re.findall(r"\(undefined\) (weak )?external (\S+) \(from (\S+)\)", run("nm", "-um", program))
    for sdk, (names, installed) in known.items():
        gone = [p for p, info in libraries if "weak" not in info and p not in installed and not (p.startswith("@rpath/") and p.split("/")[1].split(".")[0] in {i.split(".")[0] for i in inside})]
        symbols = [(lib, s) for weak, s, lib in needs if not weak and s not in names and lib not in {i.split(".")[0] for i in inside}]
        bad += bool(gone or symbols)
        print(("STOP " if gone or symbols else "ok   ") + f"{name} on {sdk[6:-4]}: {len(needs)} pieces needed, missing libraries {gone}, missing pieces {symbols[:5]}")
print("PASS" if not bad else f"NOT GOOD: {bad}")
sys.exit(bool(bad))
