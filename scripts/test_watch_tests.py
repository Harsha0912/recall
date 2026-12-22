import concurrent.futures
import pathlib
import signal
import subprocess
import sys
import tempfile
import time
import unittest

WATCH = pathlib.Path(__file__).resolve().parent / "watch_tests.py"
FAKE = """
import json, os, signal, sys, time
path = sys.argv[sys.argv.index("--event-stream-output-path") + 1]
def event(kind, test=None):
    with open(path, "a") as stream:
        stream.write(json.dumps({"kind": "event", "payload": {"kind": kind, "testID": test}}) + "\\n")
def test(name):
    return f"KitTests.{name}()/File.swift:3:2"
mode = sys.argv[1]
print("from the tests", flush=True)
event("runStarted")
event("testStarted", "KitTests.Suite")
event("testStarted", test("finished"))
event("testStarted", test("stuck"))
event("testEnded", test("finished"))
if mode == "stuck":
    time.sleep(2.5)
if mode == "steady":
    for number in range(12):
        event("testStarted", test(f"steady{number}"))
        time.sleep(0.2)
if mode == "next":
    os.remove(path)
    event("runStarted")
    event("testStarted", test("second"))
    time.sleep(2.5)
if mode == "killed":
    os.kill(os.getpid(), signal.SIGKILL)
if mode == "forever":
    time.sleep(60)
sys.exit(int(sys.argv[2]))
"""


class Watch(unittest.TestCase):
    @staticmethod
    def command(mode, code=0):
        return [sys.executable, "-IB", str(WATCH), "--quiet=1", sys.executable, "-c", FAKE, mode, str(code)]

    @classmethod
    def setUpClass(cls):
        cases = [("stuck", 0), ("stuck", 1), ("steady", 0), ("next", 0), ("killed", 0)]
        cases += [("quick", code) for code in (0, 1, 7)]
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            cls.done = dict(zip(cases, pool.map(lambda case: cls.start(cls, *case), cases)))

    def start(self, mode, code):
        return subprocess.run(self.command(mode, code), capture_output=True, text=True, timeout=30)

    def run_watch(self, mode, code=0):
        return self.done[mode, code]

    def test_a_stuck_run_names_only_the_unfinished_test_once(self):
        run = self.run_watch("stuck")
        self.assertEqual(run.returncode, 0)
        self.assertEqual(run.stderr.count("no test has started or ended"), 1)
        self.assertEqual(run.stderr.count("KitTests.stuck()"), 1)
        self.assertIn("1 tests have started and not ended", run.stderr)
        self.assertNotIn("finished()", run.stderr)

    def test_a_run_that_keeps_moving_is_left_alone(self):
        run = self.run_watch("steady")
        self.assertEqual((run.returncode, run.stderr), (0, ""))
        self.assertEqual(run.stdout, "from the tests\n")

    def test_a_new_test_process_starts_a_new_list(self):
        run = self.run_watch("next")
        self.assertIn("KitTests.second()", run.stderr)
        self.assertNotIn("KitTests.stuck()", run.stderr)

    def test_the_result_is_always_the_result_of_the_tests(self):
        for code in (0, 1, 7):
            self.assertEqual(self.run_watch("quick", code).returncode, code)
        self.assertEqual(self.run_watch("stuck", 1).returncode, 1)
        self.assertEqual(self.run_watch("killed").returncode, 128 + signal.SIGKILL)

    def test_stopping_the_watcher_stops_the_tests(self):
        with tempfile.TemporaryFile() as output:
            watcher = subprocess.Popen(self.command("forever"), stdout=output, stderr=output)
            time.sleep(0.5)
            watcher.send_signal(signal.SIGTERM)
            self.assertEqual(watcher.wait(timeout=10), 128 + signal.SIGTERM)


if __name__ == "__main__":
    unittest.main()
