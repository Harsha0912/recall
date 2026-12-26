import os
import pathlib
import re
import subprocess
import sys
import threading
import time
import uuid

CHECKS = ["programs built", "keychain of its own", "model and history", "ran to the end", "hidden check fires", "newer results moved", "nothing else moved",
          "helper same as the search code", "enough full lists", "keychain put back"]
SECURITY = "/usr/bin/security"


def read_log(text, code):
    lines = text.splitlines()

    def changed(group, name):
        found = [re.fullmatch(rf"TWO TIMES (\d+) of {group} answers changed from 10 to 110 minutes: {name}", line) for line in lines]
        numbers = [int(one[1]) for one in found if one]
        return numbers[0] if len(numbers) == 1 else None

    newer, others = changed(9, "words where newer results count"), changed(18, "all other words")
    places = [int(one[1]) for one in (re.match(r"MOVED \d+ of (\d+) places since the fixed time: ", line) for line in lines) if one]
    return {
        "ran to the end": code == 0,
        "hidden check fires": "CONTROL the hidden check fires when nothing is hidden" in lines,
        "newer results moved": newer is not None and newer >= 1,
        "nothing else moved": others == 0,
        "helper same as the search code": "HELPER same as the search code in all 9 answers with many results" in lines,
        "enough full lists": len(places) == 9 and places.count(20) >= 4,
    }


def on_a_throwaway_mac():
    asked = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.hv_vmm_present"], capture_output=True, text=True)
    user = subprocess.run(["/usr/bin/id", "-un"], capture_output=True, text=True)
    return (os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.environ.get("GITHUB_REPOSITORY") == "Recall-memory/recall-tests" and asked.stdout.strip() == "1"
            and user.stdout.strip() == "runner" and os.path.basename(os.environ.get("HOME", "")) == "runner"
            and os.path.isdir(os.environ.get("RUNNER_TEMP", "")))


def run(command, end, environment=None):
    print("$", " ".join(command), flush=True)
    began = time.monotonic()
    process = subprocess.Popen(command, env={**os.environ, **(environment or {})}, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, errors="replace")
    late = threading.Timer(max(1, end - time.time()), process.kill)
    late.start()
    said = []
    for line in process.stdout:
        print(line, end="", flush=True)
        said.append(line)
    code = process.wait()
    late.cancel()
    print(f"ENDED with {code} after {time.monotonic() - began:.0f} s", flush=True)
    return code, "".join(said)


def security(*words):
    done = subprocess.run([SECURITY, *words], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
    if done.returncode:
        raise RuntimeError(f"security {words[0]}: {done.stderr.strip()[:200]}")
    return re.findall(r'^\s*"(.+)"\s*$', done.stdout, re.M)


class Keychain:
    def __init__(self, folder):
        self.path = str(folder / "two-times.keychain-db")
        self.default, self.list = security("default-keychain", "-d", "user"), security("list-keychains", "-d", "user")
        if len(self.default) != 1 or not self.list:
            raise RuntimeError("this Mac has no usual keychain to go back to")
        word = str(uuid.uuid4())
        security("create-keychain", "-p", word, self.path)
        security("set-keychain-settings", self.path)
        security("unlock-keychain", "-p", word, self.path)

    def use(self):
        security("list-keychains", "-d", "user", "-s", self.path)
        security("default-keychain", "-d", "user", "-s", self.path)
        return all(security(what, "-d", "user") == [os.path.realpath(self.path)] or security(what, "-d", "user") == [self.path]
                   for what in ("default-keychain", "list-keychains"))

    def put_back(self):
        security("default-keychain", "-d", "user", "-s", *self.default)
        security("list-keychains", "-d", "user", "-s", *self.list)
        security("delete-keychain", self.path)
        return (security("default-keychain", "-d", "user") == self.default and security("list-keychains", "-d", "user") == self.list
                and not os.path.exists(self.path))


def work(result):
    temp = pathlib.Path(os.environ["RUNNER_TEMP"])
    folder = temp / "two-times"
    folder.mkdir()
    plan = temp / "plan.json"
    end = (plan.stat().st_mtime if plan.exists() else time.time() - 20 * 60) + 56 * 60
    print(f"{(end - time.time()) / 60:.0f} minutes left", flush=True)
    flags = ["-c", "release", "--disable-keychain", "-Xswiftc", "-enable-testing"]
    result["programs built"] = all(run(["/usr/bin/xcrun", "swift", "build", *flags, "--product", name], end)[0] == 0 for name in ("recall", "BigHistory", "ModelFetch"))
    if not result["programs built"]:
        return
    shown = subprocess.run(["/usr/bin/xcrun", "swift", "build", *flags, "--show-bin-path"], capture_output=True, text=True, check=True)
    programs = pathlib.Path(shown.stdout.strip().splitlines()[-1])
    base, models = folder / "base", folder / "models"
    base.mkdir(mode=0o700)
    models.mkdir()
    cloud = {"RECALL_CLOUD_JOB": "1", "RECALL_MODELS_DIR": str(models)}
    fetched = any(run([str(programs / "ModelFetch"), str(models)], end)[0] == 0 for _ in range(3))
    result["model and history"] = fetched and run([str(programs / "BigHistory"), str(base), "90", "1000"], end, cloud)[0] == 0
    if not result["model and history"]:
        return
    result["keychain of its own"] = False
    keychain = Keychain(folder)
    result["keychain put back"] = False
    try:
        result["keychain of its own"] = keychain.use()
        if result["keychain of its own"]:
            asked = ["/usr/bin/python3", "-B", "Tests/Big/ask.py", str(programs), str(base), str(programs / "BigHistory")]
            code, text = run(asked, end, {**cloud, "ASK_TWO_TIMES": "1"})
            result.update(read_log(text, code))
    finally:
        result["keychain put back"] = keychain.put_back()


def main():
    if not on_a_throwaway_mac():
        print("Only for the test copy's Macs on GitHub. Nothing was done.")
        return 3
    result = {}
    try:
        work(result)
    except Exception as wrong:
        print(f"STOPPED {type(wrong).__name__}: {wrong}")
        result["ran without stopping"] = False
    for name in [*CHECKS, *(name for name in result if name not in CHECKS)]:
        print(f"{'not run' if name not in result else 'fine' if result[name] else 'FAILED'}: {name}")
    failed = sum(not fine for fine in result.values())
    whole = all(name in result for name in CHECKS)
    if not whole and not failed:
        failed = 1
    print(f"CHECKS: {len(result)} ran, {failed} failed", flush=True)
    return 0 if whole and not failed else 1


if __name__ == "__main__":
    sys.exit(main())
