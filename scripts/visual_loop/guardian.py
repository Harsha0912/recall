from __future__ import annotations

import os
from pathlib import Path
import re
import select
import stat
import subprocess
import sys
import time

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from visual_loop.core import Hold, require


def listen(process, channel, *, timeout=600, recording_limit=140):
    maximum = time.monotonic() + timeout
    expiry = maximum
    while process.poll() is None:
        left = expiry - time.monotonic()
        if left <= 0:
            return False
        if select.select([channel], [], [], min(0.2, left))[0]:
            signal = os.read(channel, 1)
            if signal == b"R" and expiry == maximum:
                expiry = min(maximum, time.monotonic() + recording_limit)
            elif signal == b"P":
                expiry = maximum
            else:
                return False
    return True


def emergency_stop(process, command):
    if process.poll() is not None:
        return
    for args in (["pause"], ["quit", "--app-pid", str(process.pid)]):
        try:
            command(args)
        except (OSError, subprocess.SubprocessError):
            continue
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.terminate()
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=4)


def serve(root, bundle, revision, parent):
    from visual_loop import desktop

    require(re.fullmatch(r"/private/tmp/recall-loop-[0-9a-f]{16}", str(root))
            and root.resolve() == root and (root / "work") == Path.cwd()
            and os.getppid() == parent and parent > 1
            and stat.S_ISFIFO(os.fstat(0).st_mode)
            and os.geteuid() == os.getuid() == os.stat("/dev/console").st_uid
            and os.getuid() >= 501, "not_supervised")
    env = desktop.app_environment(root)
    require(all(os.environ.get(k) == v for k, v in env.items()), "unexpected_launch_context")
    data = root / "data"
    desktop.check_bundle(bundle, revision)
    require(desktop.read_json(data / "control.json") == desktop.initial_control()
            and desktop.read_json(data / "config.json") == desktop.test_settings()
            and os.getppid() == parent, "unsafe_start")
    command = ["/usr/bin/sandbox-exec", "-p", desktop.PROFILE]

    def stop(args):
        subprocess.run([*command, bundle / "Contents/MacOS/recall", *args, "--data-dir", data],
                       env=env, cwd=root / "work", stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=6)

    child = subprocess.Popen([*command, bundle / "Contents/MacOS/RecallApp"],
                             env=env, cwd=root / "work", stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        print(child.pid, flush=True)
        if listen(child, 0):
            return 0 if child.returncode == 0 else 1
        return 2
    finally:
        emergency_stop(child, stop)


class GuardedApp:
    def __init__(self, root, bundle, revision, env):
        self.guardian = subprocess.Popen(
            ["/usr/bin/python3", "-IB", str(Path(__file__).resolve()), root, bundle, revision,
             str(os.getpid())], cwd=root / "work", env=env, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True, bufsize=0)
        try:
            channel = self.guardian.stdout
            require(select.select([channel], [], [], 100)[0], "app_guard_timeout")
            line = channel.readline(18)
            require(re.fullmatch(rb"[1-9][0-9]{0,9}\n", line), "app_guard_failed")
            self.pid = int(line)
        except BaseException:
            self.close()
            raise

    def send(self, signal):
        require(self.guardian.stdin.write(signal) == 1, "app_guard_failed")

    def poll(self):
        return self.guardian.poll()

    def wait(self, timeout):
        return self.guardian.wait(timeout=timeout)

    @property
    def returncode(self):
        return self.guardian.returncode

    def close(self):
        self.guardian.stdin.close()
        try:
            self.guardian.wait(timeout=40)
        finally:
            self.guardian.stdout.close()


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(2)
    try:
        sys.exit(serve(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], int(sys.argv[4])))
    except (ValueError, OSError, Hold, subprocess.SubprocessError):
        sys.exit(2)
