import ctypes
import os
import re
import select
import signal
import subprocess
import sys
import time

FOLDER = os.path.join(os.environ.get("RUNNER_TEMP") or "/nonexistent", "probes")
EVERY = 5
LONGEST_WATCH = 25 * 60
LOOK_AFTER = 10
FOLDER_LIMIT = 8
TINY = "SessionSplitterTests|WeekRollupTests|RecallKitTests.answerLines|RecallKitTests.captureInterval"
WAITS = [
    ("plain", [], "plain"),
    ("taskpolicy -l 0", ["/usr/sbin/taskpolicy", "-l", "0"], "plain"),
    ("beginActivity(.latencyCritical)", [], "critical"),
    ("Task.sleep with zero tolerance", [], "exact"),
]
POLICY = re.compile(r"apptype|role|latency qos|qos clamp|darwin BG:|timer-throttling")


class Memory(ctypes.Structure):
    _fields_ = [
        ("free", ctypes.c_uint32),
        ("active", ctypes.c_uint32),
        ("inactive", ctypes.c_uint32),
        ("wired", ctypes.c_uint32),
        ("events", ctypes.c_uint64 * 9),
        ("purgeable", ctypes.c_uint32),
        ("speculative", ctypes.c_uint32),
        ("squeezing", ctypes.c_uint64 * 4),
        ("squeezed", ctypes.c_uint32),
        ("throttled", ctypes.c_uint32),
        ("file_cache", ctypes.c_uint32),
        ("internal", ctypes.c_uint32),
        ("before_squeezing", ctypes.c_uint64),
    ]


class Swap(ctypes.Structure):
    _fields_ = [
        ("total", ctypes.c_uint64),
        ("available", ctypes.c_uint64),
        ("used", ctypes.c_uint64),
        ("page", ctypes.c_uint32),
        ("encrypted", ctypes.c_uint32),
    ]


class Mac:
    def __init__(self):
        self.system = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        self.system.mach_host_self.restype = ctypes.c_uint32
        self.host = self.system.mach_host_self()
        self.page = os.sysconf("SC_PAGE_SIZE")
        self.before = self.ticks()

    def ticks(self):
        ticks = (ctypes.c_uint32 * 4)()
        count = ctypes.c_uint32(4)
        if self.system.host_statistics(
            ctypes.c_uint32(self.host), 3, ctypes.byref(ticks), ctypes.byref(count)
        ):
            raise OSError("no processor numbers")
        return list(ticks)

    def busy(self):
        now = self.ticks()
        user, system, idle, nice = [
            (new - old) & 0xFFFFFFFF for new, old in zip(now, self.before)
        ]
        self.before = now
        everything = user + system + idle + nice
        return 100 * (everything - idle) / everything if everything else 0.0

    def memory(self):
        memory = Memory()
        count = ctypes.c_uint32(ctypes.sizeof(Memory) // 4)
        if self.system.host_statistics64(
            ctypes.c_uint32(self.host), 4, ctypes.byref(memory), ctypes.byref(count)
        ):
            raise OSError("no memory numbers")
        swap = Swap()
        size = ctypes.c_size_t(ctypes.sizeof(swap))
        if self.system.sysctlbyname(
            b"vm.swapusage", ctypes.byref(swap), ctypes.byref(size), None, ctypes.c_size_t(0)
        ):
            raise OSError("no swap numbers")
        pages = (memory.free, memory.file_cache, memory.squeezed)
        return [count * self.page / 2**30 for count in pages] + [swap.used / 2**30]

    def line(self):
        free, files, squeezed, swap = self.memory()
        return (
            f"{time.strftime('%H:%M:%S', time.gmtime())} cpu {self.busy():3.0f}% "
            f"load {os.getloadavg()[0]:4.1f} free {free:.1f} files {files:.1f} "
            f"squeezed {squeezed:.1f} swap {swap:.1f} GB"
        )


def run(command, limit, **options):
    began = time.monotonic()
    try:
        done = subprocess.run(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
            preexec_fn=lambda: signal.alarm(limit),
            **options,
        )
        return done.returncode, done.stdout, time.monotonic() - began
    except OSError as problem:
        return -1, str(problem), time.monotonic() - began


def testing_program(top):
    listed = run(["/bin/ps", "-ww", "-axo", "pid=,ppid=,comm="], 5)[1]
    children = {}
    for line in listed.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3:
            children.setdefault(parts[1], []).append((parts[0], parts[2]))
    waiting = [str(top)]
    seen = set()
    while waiting:
        parent = waiting.pop()
        if parent in seen:
            continue
        seen.add(parent)
        for pid, name in children.get(parent, []):
            if "swiftpm-testing" in name:
                return pid
            waiting.append(pid)
    return None


def policy(pid):
    plain_code = run(["/usr/bin/taskinfo", pid], 5)[0]
    code, text, seconds = run(["/usr/bin/sudo", "-n", "/usr/bin/taskinfo", "--threads", pid], 5)
    lines = {}
    for line in text.splitlines():
        line = " ".join(line.split())
        if POLICY.search(line):
            lines[line] = lines.get(line, 0) + 1
    report = [
        f"taskinfo ended with {plain_code} without sudo and {code} with sudo ({seconds:.2f} s)",
        *(f"{count:3} x {line}" for line, count in lines.items()),
    ]
    if not lines:
        report += text.splitlines()[:5]
    nice = run(["/bin/ps", "-o", "nice=,pri=,state=", "-p", pid], 5)[1]
    return report + [f"nice, priority, state: {' '.join(nice.split())}"]


def watch(name):
    step = os.getppid()
    if step == 1:
        return
    os.makedirs(FOLDER, exist_ok=True)
    ending = select.kqueue()
    ending.control(
        [
            select.kevent(
                step,
                filter=select.KQ_FILTER_PROC,
                flags=select.KQ_EV_ADD,
                fflags=select.KQ_NOTE_EXIT,
            )
        ],
        0,
        0,
    )
    mac = Mac()
    began = time.monotonic()
    looks_at_tests = name != "build"
    found = None
    with open(os.path.join(FOLDER, f"{name}.busy"), "w", buffering=1) as busy:
        while time.monotonic() - began < LONGEST_WATCH and os.getppid() == step:
            if ending.control(None, 1, EVERY):
                return
            busy.write(mac.line() + "\n")
            if not looks_at_tests:
                continue
            if found is None:
                pid = testing_program(step)
                if pid:
                    found = (pid, time.monotonic())
            elif time.monotonic() - found[1] >= LOOK_AFTER:
                looks_at_tests = False
                command = run(["/bin/ps", "-ww", "-o", "command=", "-p", found[0]], 5)[1]
                with open(os.path.join(FOLDER, f"{name}.command"), "w") as file:
                    file.write(command)
                with open(os.path.join(FOLDER, f"{name}.policy"), "w") as file:
                    file.write("\n".join(policy(found[0])) + "\n")


def read(name):
    try:
        with open(os.path.join(FOLDER, name)) as file:
            return file.read()
    except OSError:
        return ""


def share(values, part):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(len(ordered) * part))]


def show():
    names = sorted(name for name in os.listdir(FOLDER) if name.endswith(".busy"))
    for name in names:
        lines = read(name).splitlines()
        numbers = [
            [float(number) for number in re.findall(r"(?<= )\d+(?:\.\d+)?", line)]
            for line in lines
        ]
        numbers = [found for found in numbers if len(found) == 6]
        step = name[: -len(".busy")]
        if not numbers:
            print(f"PROBE busy {step}: no lines")
            continue
        busy = [found[0] for found in numbers]
        print(
            f"PROBE busy {step}: {len(busy)} lines, cpu middle {share(busy, 0.5):.0f}%, "
            f"p95 {share(busy, 0.95):.0f}%, at 90% or more in "
            f"{100 * sum(value >= 90 for value in busy) / len(busy):.0f}% of them, under 50% in "
            f"{100 * sum(value < 50 for value in busy) / len(busy):.0f}%, least free and files "
            f"{min(found[2] + found[3] for found in numbers):.1f} GB, "
            f"most swap {max(found[5] for found in numbers):.1f} GB"
        )
        print(f"::group::Every {EVERY} seconds during {step}, UTC")
        print("\n".join(lines))
        print("::endgroup::")
        looked = read(f"{step}.policy").splitlines()
        if not looked and step != "build":
            looked = ["no test program was looked at"]
        for line in looked:
            print(f"PROBE policy {step}: {line}")


def waits():
    settings = run(["/usr/sbin/sysctl", "kern.timer.coalescing_enabled"], 5)[1].split()
    print(f"PROBE waits: {' '.join(settings)}")
    for tier in range(6):
        names = [f"kern.timer_coalesce_tier{tier}_{end}" for end in ("scale", "ns_max")]
        print("PROBE waits: " + " ".join(run(["/usr/sbin/sysctl", *names], 5)[1].split()))
    program = os.path.join(FOLDER, "waits")
    os.makedirs(FOLDER, exist_ok=True)
    code, text, seconds = run(
        [
            "/usr/bin/xcrun",
            "swiftc",
            "-swift-version",
            "6",
            "-parse-as-library",
            "scripts/ci_probe_waits.swift",
            "-o",
            program,
        ],
        20,
    )
    print(f"PROBE waits: compiled in {seconds:.1f} s, ended with {code}")
    if code:
        print(text[-2000:])
        return
    for name, before, way in WAITS:
        began = time.monotonic()
        waiting = subprocess.Popen(
            [*before, program, way],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            preexec_fn=lambda: signal.alarm(7),
        )
        for line in waiting.stdout:
            if line.strip() == "done":
                for found in policy(str(waiting.pid)):
                    print(f"PROBE waits, {name}: {found}")
                break
            print(f"PROBE waits, {name}: {line.strip()}")
        waiting.stdin.close()
        code = waiting.wait()
        print(
            f"PROBE waits, {name}: ended with {code} after {time.monotonic() - began:.1f} s"
        )


def together(name, commands, limit, environment=None):
    began = time.monotonic()
    running = []
    for number, command in enumerate(commands, 1):
        path = os.path.join(FOLDER, f"{name}-{number}.log".replace(" ", "-"))
        with open(path, "w") as log:
            running.append(
                (
                    number,
                    path,
                    subprocess.Popen(
                        command,
                        stdin=subprocess.DEVNULL,
                        stdout=log,
                        stderr=subprocess.STDOUT,
                        env=environment,
                        preexec_fn=lambda: signal.alarm(limit),
                    ),
                )
            )
    print(f"PROBE {name}: started at {time.strftime('%H:%M:%S', time.gmtime())}")
    while running:
        for entry in list(running):
            number, path, program = entry
            code = program.poll()
            if code is None:
                continue
            running.remove(entry)
            with open(path, errors="replace") as log:
                text = log.read()
            print(
                f"PROBE {name}, number {number}: ended with {code} "
                f"after {time.monotonic() - began:.1f} s"
            )
            for wanted in (
                r"Another instance of SwiftPM[^\n]{0,220}",
                r"[^\n]{0,80}is locked[^\n]{0,80}",
                r"Test Suite 'Selected tests' started at [^\n]*",
                r"[^\n]{0,8}Test run with [^\n]*",
            ):
                found = re.search(wanted, text)
                if found:
                    print(f"PROBE {name}, number {number}: {found.group(0).strip()}")
            if code:
                print(text[-1500:])
        time.sleep(0.05)


def direct():
    recorded = read("serial.command").split()
    if "--filter" not in recorded[:-1]:
        print("PROBE direct: the command of the running tests was not recorded")
        return None
    recorded[recorded.index("--filter") + 1] = TINY
    print("PROBE direct: " + " ".join(recorded))
    return recorded


def two():
    os.makedirs(FOLDER, exist_ok=True)
    tiny = ["swift", "test", "--skip-build", "--filter", TINY]
    together("two swift test", [tiny, tiny], 50)
    command = direct()
    if command is None:
        return
    code, text, _ = run(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-platform-path"], 5)
    if code:
        print(f"PROBE direct: no platform folder, {text.strip()}")
        return
    developer = text.strip() + "/Developer"
    environment = {
        **os.environ,
        "DYLD_FRAMEWORK_PATH": f"{developer}/Library/Frameworks",
        "DYLD_LIBRARY_PATH": f"{developer}/usr/lib",
    }
    together("one direct", [command], 9, environment)
    together("two direct", [command, command], 9, environment)


def folders():
    began = time.monotonic()
    sizes, counts = {}, {}
    waiting = [(".build", ())]
    while waiting:
        if time.monotonic() - began > FOLDER_LIMIT:
            print("PROBE saved build: stopped early, the numbers are too low")
            break
        path, place = waiting.pop()
        try:
            entries = list(os.scandir(path))
        except OSError:
            continue
        for entry in entries:
            if entry.is_dir(follow_symlinks=False):
                waiting.append((entry.path, (*place, entry.name)))
                continue
            try:
                size = entry.stat(follow_symlinks=False).st_size
            except OSError:
                continue
            for depth in range(min(len(place), 3) + 1):
                key = "/".join(place[:depth]) or "everything"
                sizes[key] = sizes.get(key, 0) + size
                counts[key] = counts.get(key, 0) + 1
    for key in sorted(sizes, key=sizes.get, reverse=True)[:25]:
        print(f"PROBE saved build: {sizes[key] / 1e6:7.0f} MB {counts[key]:7} files  {key}")
    print(f"PROBE saved build: looked for {time.monotonic() - began:.1f} s")


def main():
    parts = {"show": show, "waits": waits, "two": two, "folders": folders}
    if len(sys.argv) == 3 and sys.argv[1] == "watch":
        watch(sys.argv[2])
        return
    for name in sys.argv[1:]:
        began = time.monotonic()
        try:
            parts[name]()
        except Exception as problem:
            print(f"PROBE {name}: gave up, {type(problem).__name__}: {problem}")
        print(f"PROBE {name}: cost {time.monotonic() - began:.1f} s", flush=True)


if __name__ == "__main__":
    main()
