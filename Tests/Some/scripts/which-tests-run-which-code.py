"""Which test file runs which functions? Builds the tests with coverage and starts each test file alone.

usage: which-tests-run-which-code.py app|sound|rest PART OF [SECONDS]
rest 1 2 is the first half of all other test files. After SECONDS (45 minutes) it starts no new file and says how many are left.

Prints, packed: TABLE lines (every function with its file and lines) and one MAP line for each test file (which of them ran).
A check is one test file whose tests ran and left a profile. Tests that fail with coverage on are named, but they aren't what this counts.
"""
import base64, collections, glob, json, mmap, os, pathlib, re, shutil, subprocess, sys, time, zlib

BEGAN = time.time()
part, number, of = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
LIMIT = int(sys.argv[4]) if len(sys.argv) > 4 else 2700
temp = pathlib.Path(os.environ["RUNNER_TEMP"]) / "map"
shutil.rmtree(temp, ignore_errors=True)
temp.mkdir(parents=True)
ONE_AT_A_TIME = re.compile(r"updateProcessHealth|MCPVisual|VisualEndpoints|MCPFullImageAccess|MarkedScreenImage|timelineZoom|RealTimer|WhileEverySharedThreadIsBusy|KeepEveryCoreBusy")


def say(text):
    print(f"{time.time() - BEGAN:6.0f} s  {text}", flush=True)


def run(command, log, seconds, **more):
    with open(log, "w") as file:
        try:
            return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=file, stderr=subprocess.STDOUT, timeout=seconds, **more).returncode
        except subprocess.TimeoutExpired:
            return "too long"


def tests_of(path):
    text = path.read_text(errors="replace")
    names = re.findall(r"@Test\b(?:\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))?\s*(?:@\w+(?:\([^)]*\))?\s*)*(?:(?:public|private|fileprivate|internal|nonisolated|static|mutating)\s+)*func\s+(`[^`]+`|\w+)", text)
    return sorted({name.strip("`") for name in names})


def pack(data):
    return base64.b64encode(zlib.compress(data, 9)).decode()


files = {}
for path in sorted(pathlib.Path("Tests").rglob("*Tests/**/*.swift")):
    if found := tests_of(path):
        files[path] = found
module = lambda path: path.parts[1]
if part == "app":
    mine = [path for path in files if module(path) == "RecallAppTests"]
elif part == "sound":
    mine = [path for path in files if module(path) == "RecallAudioTests"]
else:
    mine = [path for path in files if module(path) not in ("RecallAppTests", "RecallAudioTests")]
mine = mine[number - 1 :: of]
say(f"{len(files)} test files, {len(mine)} of them here ({part} {number} of {of})")

scratch = temp / "build"
code = run(
    ["swift", "build", "--build-system", "native", "--build-tests", "--enable-code-coverage", "--disable-index-store", "-debug-info-format", "none", "--scratch-path", str(scratch)],
    temp / "build.log",
    1800,
)
say(f"build with coverage ended with {code}")
if code:
    print((temp / "build.log").read_text(errors="replace")[-3000:])
    print(f"CHECKS: {len(mine)} ran, {len(mine)} failed")
    sys.exit(1)
bundle = next(iter(glob.glob(f"{scratch}/*/debug/*.xctest/Contents/MacOS/*") or glob.glob(f"{scratch}/debug/*.xctest/Contents/MacOS/*")))
swift = subprocess.run(["xcrun", "--find", "swift"], capture_output=True, text=True, check=True).stdout.strip()
helper = pathlib.Path(swift).parent.parent / "libexec/swift/pm/swiftpm-testing-helper"
platform = pathlib.Path(subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"], capture_output=True, text=True, check=True).stdout.strip()) / "Developer"
places = {"DYLD_FRAMEWORK_PATH": f"{platform}/Library/Frameworks", "DYLD_LIBRARY_PATH": f"{platform}/usr/lib"}
tool = lambda name: subprocess.run(["xcrun", "--find", name], capture_output=True, text=True, check=True).stdout.strip()
profdata, cov = tool("llvm-profdata"), tool("llvm-cov")


def ran_in(folder):
    """The names of all functions that ran, from every program that wrote a profile."""
    profiles = [name for name in glob.glob(f"{folder}/*.profraw") if os.path.getsize(name)]
    if not profiles:
        return None
    out = folder / "ran.txt"
    if subprocess.run([profdata, "merge", "-sparse", "-text", "-failure-mode=all", *profiles, "-o", str(out)], capture_output=True).returncode:
        return None
    names, lines = set(), out.read_text(errors="replace").split("\n")
    for at, line in enumerate(lines):
        if line == "# Func Hash:" and at:
            names.add(lines[at - 1].split(".swift:")[-1])
    return names


found, seen, bad, red, left, table_from = {}, 0, [], [], 0, None
for path in mine:
    if time.time() - BEGAN > LIMIT:
        left += 1
        continue
    folder = temp / "one"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    names = files[path]
    alone = part != "rest" or bool(ONE_AT_A_TIME.search(path.name + " ".join(names)))
    pattern = f"^{module(path)}\\.(.*/)?({'|'.join(map(re.escape, names))})\\("
    began = time.time()
    code = run(
        [str(helper), "--test-bundle-path", bundle, *(["--no-parallel"] if alone else []), "--filter", pattern, bundle, "--testing-library", "swift-testing"],
        folder / "log",
        600,
        env={**os.environ, **places, "LLVM_PROFILE_FILE": f"{folder}/%p.profraw", "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": "8"},
    )
    log = (folder / "log").read_text(errors="replace")
    count = re.search(r"Test run with (\d+) tests?", log)
    functions = ran_in(folder)
    seconds = time.time() - began
    if not count or count[1] == "0" or not functions:
        bad.append(f"{path} ({code}, {count[1] if count else 'no'} tests)")
        continue
    seen += 1
    if code:
        red += [f"{path}: {name}" for name in sorted(set(re.findall(r"✘ Test (\w+)\(.*? failed after", log)))] or [f"{path}: ended with {code}"]
    found[str(path)] = (functions, round(seconds, 1), int(count[1]))
    if table_from is None:
        table_from = temp / "any.profdata"
        subprocess.run([profdata, "merge", "-sparse", *[name for name in glob.glob(f"{folder}/*.profraw") if os.path.getsize(name)], "-o", str(table_from)], check=True)
    if seen % 50 == 0:
        say(f"{seen} test files done")
say(f"{seen} test files ran, {len(bad)} didn't, {left} left for lack of time")

table = []
if table_from:
    export = temp / "export.json"
    with open(export, "wb") as file:
        subprocess.run([cov, "export", "-format=text", "-skip-expansions", "-num-threads=3", f"-instr-profile={table_from}", bundle], stdout=file, stderr=subprocess.DEVNULL, check=True)
    here = os.getcwd() + "/"
    with open(export, "rb") as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as text:
        for hit in re.finditer(rb'"filenames":\["([^"]+)"[^\]]*\](?:,"mcdc_records":\[[^\]]*\])?,"name":"((?:[^"\\]|\\.)*)","regions":\[((?:\[[^\]]*\],?)*)\]', text):
            where = hit[1].decode().replace("\\/", "/")
            if where.startswith(here + "Sources/"):
                regions = [list(map(int, one.split(b",")[:3])) for one in re.findall(rb"\[([^\]]*)\]", hit[3])]
                table.append((where[len(here) :], json.loads(b'"' + hit[2] + b'"'), min(one[0] for one in regions), max(one[2] for one in regions)))
table = sorted(set(table))
say(f"{len(table)} functions of {len({row[0] for row in table})} source files in the table")
number_of = collections.defaultdict(list)
for at, row in enumerate(table):
    number_of[row[1]].append(at)
packed = pack("\n".join("\t".join(map(str, row)) for row in table).encode())
for at in range(0, len(packed), 4000):
    print("TABLE", at // 4000, packed[at : at + 4000])
unknown = set()
for path, (functions, seconds, count) in found.items():
    bits = bytearray(len(table) // 8 + 1)
    for name in functions:
        for at in number_of.get(name, ()):
            bits[at // 8] |= 1 << at % 8
    print("MAP", path, seconds, count, pack(bytes(bits)))
for text in bad:
    print("NOT RUN", text)
for text in red:
    print("RED WITH COVERAGE", text)
say("end")
print(f"CHECKS: {seen + len(bad)} ran, {len(bad)} failed")
