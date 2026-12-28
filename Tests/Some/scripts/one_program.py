import hashlib
import os
import subprocess
import sys
import tempfile

FILES = {
    'own_program.py': (
        'c6b54b30b87005d798b472fedaf7633e9680dcec3c882e0ebf0c3b6befee183e',
        r'''import ctypes
import json
import os
import select
import signal
import subprocess
import sys
import time

LIBRARY = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
ASKS_FOR_BASICS = 3
WAIT = 10
LONGEST_HOLD = 10


class Basics(ctypes.Structure):
    _fields_ = [
        ("numbers", ctypes.c_uint32 * 12),
        ("names", ctypes.c_char * 48),
        ("more", ctypes.c_uint32 * 6),
        ("seconds", ctypes.c_uint64),
        ("micros", ctypes.c_uint64),
    ]


class NotOurs(Exception):
    pass


def read_basics(number):
    if type(number) is not int or number < 2:
        return None
    basics = Basics()
    size = ctypes.sizeof(basics)
    if LIBRARY.proc_pidinfo(
        number, ASKS_FOR_BASICS, ctypes.c_uint64(0), ctypes.byref(basics), size
    ) != size:
        return None
    return basics


def identify(number):
    basics = read_basics(number)
    if not basics:
        return None
    path = ctypes.create_string_buffer(4096)
    if LIBRARY.proc_pidpath(number, path, len(path)) <= 0:
        return None
    if basics.numbers[3] != number or basics.numbers[5] != os.getuid():
        return None
    return {
        "number": number,
        "path": os.fsdecode(path.value),
        "seconds": basics.seconds,
        "micros": basics.micros,
    }


def is_same(program):
    return bool(program) and identify(program.get("number")) == program


def is_running(program):
    basics = read_basics(program["number"]) if program else None
    return bool(basics) and basics.numbers[5] == os.getuid() and (
        basics.seconds, basics.micros
    ) == (program["seconds"], program["micros"])


def wake(program):
    if not is_running(program):
        return False
    try:
        os.kill(program["number"], signal.SIGCONT)
    except ProcessLookupError:
        return False
    return True


def running_paths():
    numbers = (ctypes.c_int * 65536)()
    count = LIBRARY.proc_listallpids(numbers, ctypes.sizeof(numbers))
    if not 0 < count < len(numbers):
        return None
    found = {}
    path = ctypes.create_string_buffer(4096)
    for number in numbers[:count]:
        if number > 0 and LIBRARY.proc_pidpath(number, path, len(path)) > 0:
            found[number] = os.fsdecode(path.value)
    return found if os.getpid() in found else None


class Lines:
    def __init__(self, source):
        self.source = source
        self.heard = b""
        self.is_over = False

    def next(self, seconds):
        end = time.monotonic() + seconds
        while b"\n" not in self.heard:
            left = end - time.monotonic()
            if self.is_over or left <= 0 or not select.select([self.source], [], [], left)[0]:
                return None
            part = os.read(self.source, 65536)
            self.is_over = not part
            self.heard += part
        line, self.heard = self.heard.split(b"\n", 1)
        return json.loads(line)


class Keeper:
    def __init__(self, command, environment=None, output=None):
        self.process = None
        path = os.path.realpath(command[0])
        if not os.path.isfile(path):
            raise NotOurs("There is no such program. Nothing was started.")
        with open(output or os.devnull, "ab") as place:
            self.process = subprocess.Popen(
                [path, *command[1:]],
                env=environment,
                stdin=subprocess.DEVNULL,
                stdout=place,
                stderr=place,
                preexec_fn=os.setpgrp,
            )
        self.program = identify(self.process.pid)
        if not self.program or self.program["path"] != path:
            self.close()
            raise NotOurs("The started program can't be recognized. It was closed again.")

    def is_over(self):
        return self.process.poll() is not None

    def signal_child(self, wanted):
        if self.is_over():
            return False
        self.process.send_signal(wanted)
        return True

    def is_unchanged(self):
        return self.program["number"] == self.process.pid and is_same(self.program)

    def hold(self, seconds, held=lambda: None):
        if not 0 < seconds <= LONGEST_HOLD:
            raise NotOurs("This halt is too long. Nothing was stopped.")
        if self.is_over() or not self.is_unchanged() or not self.signal_child(signal.SIGSTOP):
            raise NotOurs("The program is another one or gone. Nothing was stopped.")
        try:
            held()
            time.sleep(seconds)
        finally:
            self.signal_child(signal.SIGCONT)

    def close(self):
        for wanted in (signal.SIGTERM, signal.SIGKILL):
            self.signal_child(signal.SIGCONT)
            self.signal_child(wanted)
            end = time.monotonic() + WAIT
            while time.monotonic() < end:
                if self.is_over():
                    return True
                time.sleep(0.05)
        return self.is_over()


def answer(**words):
    try:
        os.write(1, json.dumps(words).encode() + b"\n")
    except OSError:
        pass


def keep():
    for name in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(name, lambda *_: None)
    orders = Lines(0)
    first = orders.next(WAIT)
    if not first:
        return
    end = time.clock_gettime(time.CLOCK_MONOTONIC) + first["limit"]
    try:
        keeper = Keeper(first["command"], first["environment"], first["output"])
    except (NotOurs, OSError) as problem:
        answer(problem=str(problem))
        return
    try:
        answer(program=keeper.program)
        while not orders.is_over and (
            left := end - time.clock_gettime(time.CLOCK_MONOTONIC)
        ) > 0:
            order = orders.next(min(left, 1))
            keeper.is_over()
            if order and "hold" in order:
                try:
                    keeper.hold(order["hold"], held=lambda: answer(held=True))
                    answer(held=False)
                except NotOurs as problem:
                    answer(problem=str(problem))
            elif order:
                break
    finally:
        answer(closed=keeper.close())


class OwnProgram:
    def __init__(self, command, limit, environment=None, output=None):
        self.keeper = subprocess.Popen(
            [sys.executable, "-I", os.path.realpath(__file__), "--keep"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        self.answers = Lines(self.keeper.stdout.fileno())
        environment = dict(os.environ if environment is None else environment)
        self.ask(command=command, limit=limit, environment=environment, output=output)
        found = self.answers.next(2 * WAIT) or {"problem": "The keeper didn't answer."}
        self.program = found.get("program")
        if not self.program:
            self.keeper.stdin.close()
            raise NotOurs(found["problem"])

    def ask(self, **words):
        try:
            self.keeper.stdin.write(json.dumps(words).encode() + b"\n")
            self.keeper.stdin.flush()
        except (OSError, ValueError):
            pass

    @property
    def is_running(self):
        return is_running(self.program)

    def hold(self, seconds, while_held=lambda: None):
        self.ask(hold=seconds)
        try:
            found = self.answers.next(WAIT) or {"problem": "The keeper didn't answer."}
            if not found.get("held"):
                raise NotOurs(found.get("problem", "The program is gone. Nothing was stopped."))
            while_held()
            if (self.answers.next(seconds + 5) or {}).get("held") is not False:
                raise NotOurs("The keeper is gone. The program was let go on.")
        except BaseException:
            wake(self.program)
            raise

    def close(self):
        self.ask(close=True)
        end = time.monotonic() + 3 * WAIT
        closed = None
        while closed is None and not self.answers.is_over and time.monotonic() < end:
            closed = (self.answers.next(1) or {}).get("closed")
        try:
            self.keeper.stdin.close()
        except OSError:
            pass
        if closed is None:
            wake(self.program)
        end = time.monotonic() + 3
        while is_running(self.program) and time.monotonic() < end:
            time.sleep(0.05)
        return not is_running(self.program)


if __name__ == "__main__" and sys.argv[1:] == ["--keep"]:
    keep()
''',
    ),
    'own_program_check.py': (
        '973f12dab6461e14aa745371d2e82b7a9fa0c25c7d271409de8f7bb410fda174',
        r'''import os
import signal
import subprocess
import sys
import tempfile
import threading
import time

import own_program
from own_program import (
    Keeper, NotOurs, OwnProgram, identify, is_same, read_basics, running_paths, wake,
)

TICKS = """trap 'echo ended >> "$1.end"; exit 0' TERM
while :; do echo >> "$1"; /bin/sleep 0.05; done"""
DEAF = "trap '' TERM; while :; do echo >> \"$1\"; /bin/sleep 0.05; done"
RUNNER = """
import json, os, sys, time
from own_program import OwnProgram
own = OwnProgram(["/bin/bash", "-c", sys.argv[1], "ticks", sys.argv[2]], 60)
while not os.path.exists(sys.argv[2]):
    time.sleep(0.05)
print(own.keeper.pid, json.dumps(own.program), sep="\\n", flush=True)
if sys.argv[3] == "hold":
    own.hold(5, while_held=lambda: print("held", flush=True))
time.sleep(60)
"""
EARLY = """
import sys, time
import own_program
def told(self, seconds):
    print("told", flush=True)
    time.sleep(60)
own_program.Lines.next = told
own_program.OwnProgram(["/bin/bash", "-c", sys.argv[1], "ticks", sys.argv[2]], 60)
"""
HERE = os.path.dirname(os.path.realpath(__file__))
HALTED = 4
folder = tempfile.mkdtemp(prefix="own-program-")
failed = []


def check(name, good):
    print(("ok    " if good else "FAIL  ") + name, flush=True)
    if not good:
        failed.append(name)


def size(file):
    return os.path.getsize(file) if os.path.exists(file) else 0


def moves(file, seconds=0.6):
    before = size(file)
    time.sleep(seconds)
    return size(file) > before


def goes_on(file, seconds=10):
    before = size(file)
    return until(lambda: size(file) > before, seconds)


def until(wanted, seconds=20):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if wanted():
            return True
        time.sleep(0.05)
    return False


def end_by_force(program):
    if is_same(program):
        os.kill(program["number"], signal.SIGKILL)
        return True
    return False


def is_halted(program):
    basics = read_basics(program["number"])
    return bool(basics) and basics.numbers[1] == HALTED


def place(name):
    return os.path.join(folder, name)


def loop(name, script=TICKS):
    return ["/bin/bash", "-c", script, "ticks", place(name)]


def start(name, script=TICKS, limit=60):
    own = OwnProgram(loop(name, script), limit)
    until(lambda: size(place(name)) > 0)
    return own, place(name)


def normal_way():
    own, file = start("normal")
    seen = []
    own.hold(2, while_held=lambda: (
        time.sleep(0.3), seen.append(is_halted(own.program)), seen.append(moves(file))
    ))
    check("normal: a held program stands still", seen == [True, False])
    check("normal: it's no longer halted", not is_halted(own.program))
    check("normal: it goes on by itself", goes_on(file))
    check("normal: closing ends it", own.close() and not is_same(own.program))
    check("normal: it ended the friendly way", size(file + ".end") > 0)
    try:
        own.hold(1)
        check("normal: a closed program is never held", False)
    except NotOurs:
        check("normal: a closed program is never held", True)


def script_ends(ending, state):
    name = f"{ending.name}-{state}"
    runner = subprocess.Popen(
        [sys.executable, "-c", RUNNER, TICKS, place(name), state],
        stdout=subprocess.PIPE, text=True, cwd=HERE,
    )
    runner.stdout.readline()
    program = own_program.json.loads(runner.stdout.readline())
    if state == "hold":
        runner.stdout.readline()
        time.sleep(0.3)
        check(f"{name}: held before", is_halted(program) and not moves(place(name)))
    begun = time.monotonic()
    ticks = size(place(name))
    runner.send_signal(ending)
    if ending == signal.SIGSTOP:
        check(f"{name}: goes on although the script hangs",
              until(lambda: moves(place(name), 0.3), 8) and is_same(program))
        runner.kill()
    runner.wait()
    check(f"{name}: goes on and is closed", until(lambda: not is_same(program)))
    check(f"{name}: it ran again before its end", size(place(name) + ".end") > 0)
    print(f"{name}: gone after {time.monotonic() - begun:.1f} seconds, "
          f"{ticks} lines before and {size(place(name)) - ticks} after", flush=True)


def both_end():
    runner = subprocess.Popen(
        [sys.executable, "-c", RUNNER, TICKS, place("both"), "hold"],
        stdout=subprocess.PIPE, text=True, cwd=HERE,
    )
    keeper = identify(int(runner.stdout.readline()))
    program = own_program.json.loads(runner.stdout.readline())
    runner.stdout.readline()
    time.sleep(0.3)
    check("both killed: held before", is_halted(program))
    runner.send_signal(signal.SIGSTOP)
    check("both killed: the keeper is found", end_by_force(keeper))
    runner.kill()
    runner.wait()
    check("both killed: nothing stays halted", until(lambda: not is_halted(program), 5))
    check("both killed: it's gone", until(lambda: not is_same(program), 5))
    end_by_force(program)


def keeper_ends():
    own, file = start("keeper")
    try:
        own.hold(3, while_held=own.keeper.kill)
        check("keeper killed: the script notices", False)
    except NotOurs:
        check("keeper killed: nothing stays halted", until(lambda: not is_halted(own.program), 5))
    closed = own.close()
    check("keeper killed: the script says rightly whether it still runs", closed != goes_on(file, 3))
    end_by_force(own.program)


def without_keeper():
    own, file = start("orphan")
    own.keeper.kill()
    own.keeper.wait()
    sent = []
    real = own_program.os.kill
    own_program.os.kill = lambda *order: sent.append(order)
    try:
        closed = own.close()
    finally:
        own_program.os.kill = real
    check("without its keeper it's only woken, never closed",
          sent == [(own.program["number"], signal.SIGCONT)])
    check("and the script says that it still runs", not closed and goes_on(file))
    end_by_force(own.program)


def wrong_number(beside):
    right = beside.program
    sent = []
    real = own_program.os.kill
    own_program.os.kill = lambda *order: sent.append(order)
    try:
        for number in (0, 1, -1, "", None, True, "2", os.getppid()):
            wake({**right, "number": number})
        for field, value in (("micros", right["micros"] + 1), ("seconds", 1)):
            wake({**right, field: value})
        wake({})
        wake(None)
        check("wrong number or start time: nobody is woken", sent == [])
        wake({**right, "path": "/bin/zsh"})
        check("the right one is woken, also under another path", sent == [(right["number"], signal.SIGCONT)])
    finally:
        own_program.os.kill = real
    keeper = Keeper(loop("mixed"))
    until(lambda: size(place("mixed")) > 0)
    own = keeper.program
    try:
        for name, changed in (
            ("number", {"number": right["number"]}),
            ("whole program", right),
            ("start time", {"micros": own["micros"] + 1}),
            ("path", {"path": "/bin/zsh"}),
        ):
            keeper.program = {**own, **changed}
            try:
                keeper.hold(1)
                check(f"the keeper refuses another {name}", False)
            except NotOurs:
                check(f"the keeper refuses another {name}", goes_on(place("mixed")))
        keeper.program = own
        for seconds in (0, -1, 60):
            try:
                keeper.hold(seconds)
                check(f"a halt of {seconds} seconds is refused", False)
            except NotOurs:
                check(f"a halt of {seconds} seconds is refused", True)
        keeper.program = {**own, "path": "/bin/zsh"}
    finally:
        closed = keeper.close()
    check("its own child is closed also under another path", closed and not is_same(own))


def collected_number():
    keeper = Keeper(["/bin/bash", "-c", "/bin/sleep 0.5; true"])
    keeper.process.wait()
    sent = []
    real = own_program.os.kill
    own_program.os.kill = lambda *order: sent.append(order)
    try:
        for wanted in (signal.SIGCONT, signal.SIGTERM, signal.SIGKILL):
            keeper.signal_child(wanted)
        closed = keeper.close()
    finally:
        own_program.os.kill = real
    check("a number that was collected gets no signal from its parent", closed and sent == [])


def not_recognized():
    try:
        OwnProgram(["/BIN/bash", *loop("unrecognized")[1:]], 60)
        check("a program under another spelling is refused", False)
    except NotOurs as problem:
        check("a program under another spelling is refused", "closed again" in str(problem))
    check("and doesn't keep running", not moves(place("unrecognized")))


def script_ends_at_once():
    runner = subprocess.Popen(
        [sys.executable, "-c", EARLY, TICKS, place("early")], stdout=subprocess.PIPE, cwd=HERE,
    )
    runner.stdout.readline()
    check("script killed before the first answer: it started", until(lambda: size(place("early")) > 0, 10))
    runner.kill()
    runner.wait()
    check("script killed before the first answer: it's closed",
          until(lambda: size(place("early") + ".end") > 0) and not moves(place("early")))


def other_ends():
    own, _ = start("deaf", DEAF)
    check("a program that ignores the friendly end is closed too", own.close())


def time_limit():
    own, _ = start("limit", limit=2)
    check("after its time limit it's closed", until(lambda: not own.is_running))
    own.close()


def ends_itself():
    own = OwnProgram(["/bin/bash", "-c", "/bin/sleep 0.5; true"], 60)
    until(lambda: not own.is_running)
    try:
        own.hold(1)
        check("a program that ended itself is never held", False)
    except NotOurs:
        check("a program that ended itself is never held", own.close())


def ended_early():
    silent = {}
    for moment in ("at once", "after its first line"):
        silent[moment] = 0
        for turn in range(10):
            file = place(f"early {moment} {turn}")
            child = subprocess.Popen(["/bin/bash", "-c", TICKS, "ticks", file])
            if moment != "at once":
                until(lambda: size(file) > 0)
            child.send_signal(signal.SIGTERM)
            child.wait()
            silent[moment] += size(file + ".end") == 0
    print("asked to end, but without a word, of 10 each:", silent, flush=True)


def guarded(work):
    try:
        work()
    except Exception as problem:
        check(f"{type(problem).__name__}: {problem}", False)


def watch_neighbor():
    while not done.wait(0.02):
        if is_halted(neighbor.program):
            halts.append(time.monotonic())


neighbor, beside = start("neighbor", limit=300)
done, halts = threading.Event(), []
watcher = threading.Thread(target=watch_neighbor)
watcher.start()
try:
    check("the list of programs has this one's loop",
          (running_paths() or {}).get(neighbor.program["number"]) == neighbor.program["path"])
    guarded(lambda: wrong_number(neighbor))
    guarded(collected_number)
    guarded(without_keeper)
    ended_early()
    parts = [
        normal_way, keeper_ends, other_ends, time_limit, ends_itself, not_recognized,
        script_ends_at_once, both_end,
    ] + [
        lambda ending=ending, state=state: script_ends(ending, state)
        for ending in (signal.SIGKILL, signal.SIGHUP, signal.SIGSTOP)
        for state in ("hold", "run")
    ]
    threads = [threading.Thread(target=guarded, args=(part,)) for part in parts]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    check("the program beside them was never halted", halts == [])
    check("the program beside them still runs", goes_on(beside) and neighbor.is_running)
finally:
    done.set()
    watcher.join()
    neighbor.close()
print("RESULT", f"{len(failed)} failed", *failed, sep="  ")
sys.exit(1 if failed else 0)
''',
    ),
    'test_copy_check.py': (
        '6832f08dedcb461c14002b5bed80ea35b8f3c5d366f5db21e2d81da71d356168',
        r'''import json
import os
import sys
import tempfile
import time

from own_program import OwnProgram

program, revision = os.path.realpath(sys.argv[1]), sys.argv[2]
if os.environ.get("GITHUB_ACTIONS") != "true":
    sys.exit("Only on GitHub's Macs.")
folder = os.path.realpath(tempfile.mkdtemp(prefix="test-copy-"))
data, models = os.path.join(folder, "data"), os.path.join(folder, "models")
os.makedirs(data)
os.makedirs(models)
control = {"paused": False, "callMode": False, "visualRecordEnabled": False, "microphone": False}
for name, words in (
    ("control.json", control),
    ("onboarding.json", {"skipped": ["accessibility", "screenRecording", "microphone"]}),
):
    with open(os.path.join(data, name), "w") as file:
        json.dump(words, file)
environment = {name: text for name, text in os.environ.items() if not name.startswith("RECALL_")}
environment.update(
    RECALL_TEST_HOOKS="1",
    RECALL_DATA_DIR=data,
    RECALL_MODELS_DIR=models,
    RECALL_KEYCHAIN_SERVICE=f"recall-copy-test-{os.getpid()}",
)


def read(name):
    try:
        with open(os.path.join(data, name)) as file:
            return json.load(file)
    except (OSError, ValueError):
        return {}


copy = OwnProgram([program], 120, environment, os.path.join(folder, "copy.log"))
try:
    end = time.monotonic() + 90
    is_ready = False
    while not is_ready and copy.is_running and time.monotonic() < end:
        time.sleep(0.5)
        status = read("app-status.json")
        is_ready = (
            status.get("pid") == copy.program["number"]
            and status.get("verificationRevision") == revision
            and status.get("databaseOpen") is True
            and read("control.json").get("paused") is False
        )
    print("ready:", is_ready)
finally:
    begun = time.monotonic()
    is_closed = copy.close()
print("closed:", is_closed, f"after {time.monotonic() - begun:.1f} seconds")
with open(os.path.join(folder, "copy.log"), "rb") as file:
    print("log lines:", sum(1 for _ in file))
sys.exit(0 if is_ready and is_closed else 1)
''',
    ),
    'look_after.py': (
        'f4fa72919c295fe404bd92d837f503946b9d5b9fca45f5c07209ce2d52d68826',
        r'''import json
import os
import signal
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from own_program import identify, read_basics, running_paths

USAGE = """usage: look_after.py note FOLDER NUMBER FULL_PROGRAM_PATH
       look_after.py look FOLDER
       look_after.py wake FOLDER     only if it's halted
       look_after.py wait FOLDER     only if it isn't halted, sends nothing
       look_after.py end FOLDER"""
HALTED = 4
PATIENCE = 30
KINDS = {"number": int, "path": str, "seconds": int, "micros": int, "user": int}


def refuse(why):
    print(f"REFUSED: {why} Nothing was signaled.", flush=True)
    sys.exit(3)


def describe(number):
    found = identify(number)
    return {**found, "user": os.getuid()} if found else None


def read_note():
    try:
        with open(os.path.join(folder, "program.json")) as file:
            note = json.load(file)
    except (OSError, ValueError):
        refuse("The note can't be read.")
    if type(note) is not dict or set(note) != set(KINDS):
        refuse("The note has the wrong parts.")
    if any(type(note[name]) is not kind for name, kind in KINDS.items()) or note["number"] < 2:
        refuse("The note has a wrong value.")
    return note


def is_halted(number):
    basics = read_basics(number)
    return bool(basics) and basics.numbers[1] == HALTED


def is_there(note):
    basics = read_basics(note["number"])
    return bool(basics) and (basics.seconds, basics.micros) == (note["seconds"], note["micros"])


def once(name):
    try:
        place = os.open(os.path.join(folder, name), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        refuse("This was already done once.")
    os.close(place)


def write_note(number, program):
    if not number.isascii() or not number.isdecimal() or int(number) < 2:
        refuse("This is no process number.")
    found = describe(int(number))
    if not found or found["path"] != os.path.realpath(program):
        refuse("This number belongs to another program or to none.")
    try:
        with open(os.path.join(folder, "program.json"), "x") as file:
            json.dump(found, file)
    except FileExistsError:
        refuse("There is a note already. Take a fresh folder.")
    print("noted", found)


def look():
    note = read_note()
    if not is_there(note):
        print("GONE")
    elif describe(note["number"]) != note:
        print("STILL THERE, but something is different")
    else:
        print("STILL THERE,", "halted" if is_halted(note["number"]) else "not halted")
    name = os.path.basename(note["path"])
    found = running_paths()
    if found is None:
        print(f"nobody can tell whether a {name} runs")
    else:
        left = sorted(number for number, path in found.items() if os.path.basename(path) == name)
        print(f"{name} still runs: {left}" if left else f"no {name} runs")


def wake():
    note = read_note()
    if describe(note["number"]) != note:
        refuse("The program is gone or another one.")
    if not is_halted(note["number"]):
        refuse("The program isn't halted.")
    once("begun")
    if describe(note["number"]) != note:
        refuse("The program is gone or another one.")
    os.kill(note["number"], signal.SIGCONT)
    print(f"woken once. It now has {PATIENCE} seconds to be quit the normal way.")


def wait():
    note = read_note()
    if describe(note["number"]) != note:
        refuse("The program is gone or another one.")
    if is_halted(note["number"]):
        refuse("The program is halted.")
    once("begun")
    print(f"nothing was signaled. It now has {PATIENCE} seconds to be quit the normal way.")


def end():
    note = read_note()
    try:
        since = time.time() - os.stat(os.path.join(folder, "begun")).st_mtime
    except OSError:
        refuse("It never got its time to be quit the normal way.")
    if since < PATIENCE:
        refuse(f"It still has {PATIENCE - since:.0f} seconds.")
    if describe(note["number"]) != note:
        refuse("The program is gone or another one.")
    once("asked")
    if describe(note["number"]) != note:
        refuse("The program is gone or another one.")
    os.kill(note["number"], signal.SIGTERM)
    limit = time.monotonic() + 15
    while is_there(note) and time.monotonic() < limit:
        time.sleep(0.1)
    print("asked once to end:", "STILL THERE, leave it as it is" if is_there(note) else "GONE")


words = sys.argv[1:]
wanted = {"note": 4, "look": 2, "wake": 2, "wait": 2, "end": 2}
if not words or wanted.get(words[0]) != len(words):
    sys.exit(USAGE)
folder = os.path.realpath(words[1])
if words[0] == "note":
    write_note(*words[2:])
else:
    {"look": look, "wake": wake, "wait": wait, "end": end}[words[0]]()
''',
    ),
    'look_after_check.py': (
        'ee96a0f1c3ca0b1e29e6d3dfaf2790558c61d2cc8504463fc8aae9f24fbbf5de',
        r'''import json
import os
import signal
import subprocess
import sys
import tempfile
import time

from own_program import identify, read_basics

HERE = os.path.dirname(os.path.realpath(__file__))
TICKS = """trap 'echo ended >> "$1.end"; exit 0' TERM
while :; do echo >> "$1"; /bin/sleep 0.05; done"""
folder = os.path.realpath(tempfile.mkdtemp(prefix="look-after-"))
failed = []


def check(name, good):
    print(("ok    " if good else "FAIL  ") + name, flush=True)
    if not good:
        failed.append(name)


def size(file):
    return os.path.getsize(file) if os.path.exists(file) else 0


def until(wanted, seconds=10):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if wanted():
            return True
        time.sleep(0.05)
    return False


def start(name):
    file = os.path.join(folder, name)
    process = subprocess.Popen(
        ["/bin/bash", "-c", TICKS, "ticks", file], stdin=subprocess.DEVNULL, start_new_session=True,
    )
    until(lambda: size(file) > 0)
    return process, file


def is_halted(process):
    basics = read_basics(process.pid)
    return bool(basics) and basics.numbers[1] == 4


def run(*words):
    found = subprocess.run(
        [sys.executable, os.path.join(HERE, "look_after.py"), *words],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60,
    )
    return found.returncode, found.stdout


def refuses(*words):
    code, text = run(*words)
    return code == 3 and "REFUSED" in text


program, file = start("program")
other, _ = start("other")
runs_on, runs_on_file = start("runs-on")
notes = os.path.join(folder, "notes")
os.mkdir(notes)
note_file = os.path.join(notes, "program.json")
other_notes = os.path.join(folder, "other-notes")
os.mkdir(other_notes)
try:
    for number in ("0", "1", "-1", "", "x", str(os.getppid())):
        check(f"note: refuses {'its starter' if number == str(os.getppid()) else repr(number)}",
              refuses("note", notes, number, "/bin/bash"))
    check("note: refuses another path", refuses("note", notes, str(program.pid), "/bin/zsh"))
    check("note: takes the right one", run("note", notes, str(program.pid), "/bin/bash")[0] == 0)
    check("note: never writes over an older one", refuses("note", notes, str(program.pid), "/bin/bash"))
    with open(note_file) as text:
        right = json.load(text)
    check("wake: refuses a program that isn't halted", refuses("wake", notes))
    check("end: refuses before it was woken", refuses("end", notes))

    for process in (program, other):
        process.send_signal(signal.SIGSTOP)
    check("both are halted", until(lambda: is_halted(program) and is_halted(other)))
    check("look: says halted", "STILL THERE, halted" in run("look", notes)[1])
    check("wait: refuses a halted program", refuses("wait", notes))
    run("note", other_notes, str(runs_on.pid), "/bin/bash")
    check("wait: takes one that runs on", run("wait", other_notes)[0] == 0 and not is_halted(runs_on))
    check("wait: never a second time", refuses("wait", other_notes) and refuses("wake", other_notes))
    wrong = [
        ("number", {**right, "number": other.pid}),
        ("number 0", {**right, "number": 0}),
        ("number 1", {**right, "number": 1}),
        ("number -1", {**right, "number": -1}),
        ("empty number", {**right, "number": ""}),
        ("path", {**right, "path": "/bin/zsh"}),
        ("start time", {**right, "micros": right["micros"] + 1}),
        ("user", {**right, "user": right["user"] + 1}),
        ("missing part", {name: right[name] for name in right if name != "user"}),
    ]
    for name, changed in wrong:
        with open(note_file, "w") as text:
            json.dump(changed, text)
        check(f"wake: refuses a wrong {name}",
              refuses("wake", notes) and is_halted(program) and is_halted(other))
    with open(note_file, "w") as text:
        text.write("{")
    check("wake: refuses a note it can't read", refuses("wake", notes) and is_halted(program))
    with open(note_file, "w") as text:
        json.dump(right, text)

    check("wake: wakes the right one", run("wake", notes)[0] == 0 and until(lambda: not is_halted(program)))
    woken = time.monotonic()
    check("wake: the other one stays halted", is_halted(other))
    program.send_signal(signal.SIGSTOP)
    until(lambda: is_halted(program))
    check("wake: never a second time", refuses("wake", notes) and is_halted(program))
    program.send_signal(signal.SIGCONT)
    check("end: refuses before the 30 seconds are over", refuses("end", notes))
    time.sleep(max(0, 31 - (time.monotonic() - woken)))
    for name, changed in wrong:
        with open(note_file, "w") as text:
            json.dump(changed, text)
        check(f"end: refuses a wrong {name}", refuses("end", notes) and program.poll() is None)
    with open(note_file, "w") as text:
        json.dump(right, text)
    before = size(file)
    check("it still runs", until(lambda: size(file) > before))
    code, text = run("end", notes)
    check("end: ends the right one the ordinary way", program.wait(5) == 0 and size(file + ".end") > 0)
    check("end: never a second time", refuses("end", notes))
    check("end: ends one that ran on",
          run("end", other_notes)[0] == 0 and runs_on.wait(5) == 0 and size(runs_on_file + ".end") > 0)
    check("look: says gone", "GONE" in run("look", notes)[1])
    check("the other one never got a signal", is_halted(other) and identify(other.pid) is not None)
finally:
    for process in (program, other, runs_on):
        process.kill()
        process.wait()
print("RESULT", f"{len(failed)} failed", *failed, sep="  ")
sys.exit(1 if failed else 0)
''',
    ),
}
WALL = "(version 1)(allow default)(deny signal)(allow signal (target same-sandbox))"

if os.environ.get("GITHUB_ACTIONS") != "true":
    sys.exit("Only on GitHub's Macs.")
folder = tempfile.mkdtemp(prefix="one-program-", dir=os.environ["RUNNER_TEMP"])
os.environ["TMPDIR"] = folder
for name, (digest, text) in FILES.items():
    if hashlib.sha256(text.encode()).hexdigest() != digest:
        sys.exit(f"{name} has changed")
    with open(os.path.join(folder, name), "w") as file:
        file.write(text)
ran = failed = 0


def count(name, good):
    global ran, failed
    ran += 1
    failed += not good
    print(("ok    " if good else "FAIL  ") + name, flush=True)


def loop(name, script, checks, wall=False):
    command = [sys.executable, os.path.join(folder, script)]
    found = subprocess.run(
        (["/usr/bin/sandbox-exec", "-p", WALL] if wall else []) + command,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=300,
    )
    lines = found.stdout.splitlines()
    for line in lines:
        if line.startswith(("ok    ", "FAIL  ")):
            count(f"{name}: {line[6:]}", line.startswith("ok"))
        else:
            print(f"{name}: {line}", flush=True)
    seen = sum(line.startswith(("ok    ", "FAIL  ")) for line in lines)
    count(f"{name}: ended with 0, without a red and with all {checks} checks", (
        found.returncode == 0 and seen == checks
        and any(line.split() == ["RESULT", "0", "failed"] for line in lines)
    ))


loop("plain", "own_program_check.py", 52)
loop("wall", "own_program_check.py", 52, wall=True)
loop("after", "look_after_check.py", 45)
log = os.path.join(folder, "build.log")
with open(log, "w") as output:
    built = subprocess.run(
        ["bash", "scripts/build-app.sh"], stdout=output, stderr=subprocess.STDOUT,
        env={**os.environ, "RECALL_VERIFICATION_ONLY": "1", "RECALL_SIGN_IDENTITY": "-"},
    ).returncode == 0
count("a test-only copy is built", built)
if built:
    revision = subprocess.run(
        ["git", "rev-parse", "HEAD"], capture_output=True, text=True, check=True
    ).stdout.strip()
    copy = subprocess.run(
        ["/usr/bin/sandbox-exec", "-p", WALL, sys.executable,
         os.path.join(folder, "test_copy_check.py"),
         "build/Recall.app/Contents/MacOS/RecallApp", revision],
        timeout=300,
    )
    count("wall: the copy gets ready and closes", copy.returncode == 0)
else:
    with open(log, errors="replace") as file:
        print("".join(file.readlines()[-20:]))
print(f"CHECKS: {ran} ran, {failed} failed")
sys.exit(1 if failed else 0)
