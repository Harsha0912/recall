from __future__ import annotations

from contextlib import contextmanager
import os
import signal
import subprocess
import time

from .core import require


def exited(pid):
    require(type(pid) is int and pid > 1, "invalid_child")
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def group_exited(process):
    process.poll()
    try:
        os.killpg(process.pid, 0)
    except ProcessLookupError:
        return True
    return False


def drain(process):
    forced = False
    for sig, limit in ((None, 2), (signal.SIGTERM, 5), (signal.SIGKILL, 3)):
        if group_exited(process):
            return forced
        if sig is not None:
            try:
                os.killpg(process.pid, sig)
                forced = True
            except ProcessLookupError:
                process.wait(timeout=1)
                return forced
        until = time.monotonic() + limit
        while time.monotonic() < until:
            if group_exited(process):
                return forced
            time.sleep(0.05)
    require(group_exited(process), "children_not_stopped")
    return forced


@contextmanager
def group(cleanup, label, *args, **kwargs):
    cleanup[label] = "not_started"
    child = subprocess.Popen(*args, start_new_session=True, **kwargs)
    cleanup[label] = "unconfirmed"
    try:
        yield child
    finally:
        forced = drain(child)
        cleanup[label] = "forced" if forced else "exited" if child.returncode == 0 else "failed"
    require(not forced and child.returncode == 0, "child_exit_failure")
