import argparse
import fcntl
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

CONTAINERS = {"Apple_APFS", "7C3457EF-0000-11AA-AA11-00306543ECAC"}
OLD = b"old"
NEW = b"new"


class Unusable(Exception):
    pass


def run(*command, check=True):
    done = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and done.returncode != 0:
        words = done.stderr.decode(errors="replace").strip()
        raise Unusable(f"{command[0]} {command[1]} ended with {done.returncode}: {words}")
    return done


class Disk:
    attached = []

    def __init__(self, image, mount=None, readonly=False):
        options = ["-plist", "-nobrowse", "-noverify", "-noautofsck", "-noautoopen"]
        options += ["-readonly"] if readonly else []
        options += ["-mountpoint", mount] if mount else ["-nomount"]
        found = plistlib.loads(run("hdiutil", "attach", *options, image).stdout)
        self.entries = found["system-entities"]
        whole = [e["dev-entry"] for e in self.entries if "partition_scheme" in e.get("content-hint", "")]
        if not whole:
            raise RuntimeError(f"no whole disk in {self.entries}")
        self.device = whole[0]
        Disk.attached.append(self)
        if mount:
            mounts = [e.get("mount-point") for e in self.entries]
            places = [os.path.realpath(m) for m in mounts if m]
            above = os.stat(os.path.dirname(mount)).st_dev
            if os.path.realpath(mount) not in places or os.stat(mount).st_dev == above:
                self.detach()
                raise Unusable("the image is attached, but not mounted where it should be")

    @property
    def container(self):
        found = [e["dev-entry"] for e in self.entries if e.get("content-hint") in CONTAINERS]
        if not found:
            raise RuntimeError(f"no container in {self.entries}")
        return found[0]

    def detach(self):
        for attempt in range(5):
            force = ["-force"] if attempt > 2 else []
            if run("hdiutil", "detach", *force, self.device, check=False).returncode == 0:
                Disk.attached.remove(self)
                return
            time.sleep(1)
        raise RuntimeError(f"could not detach {self.device}")


def write(path, data, flush=False):
    with open(path, "wb") as file:
        file.write(data)
        file.flush()
        if flush:
            os.fsync(file.fileno())


def read(path):
    try:
        with open(path, "rb") as file:
            return file.read()
    except FileNotFoundError:
        return None


def flush_file(path):
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def full_flush(folder):
    descriptor = os.open(folder, os.O_RDONLY)
    try:
        fcntl.fcntl(descriptor, fcntl.F_FULLFSYNC)
    finally:
        os.close(descriptor)


def remove(folder, flushed_first):
    os.unlink(os.path.join(folder, "target"))


def replace(folder, flushed_first):
    fresh = os.path.join(folder, "fresh")
    write(fresh, NEW, flush=flushed_first)
    os.rename(fresh, os.path.join(folder, "target"))


def create(folder, flushed_first):
    write(os.path.join(folder, "target"), NEW, flush=flushed_first)


class Group:
    def __init__(self, name, change, before, after, flushes, small, full, first=True):
        self.name = name
        self.change = change
        self.before = before
        self.after = after
        self.flushes = flushes
        self.rounds = {"small": small, "full": full}
        self.first = first


GROUPS = [
    Group("remove, no flush", remove, OLD, None, "", 10, 30),
    Group("remove, folder flushed", remove, OLD, None, "folder", 10, 100),
    Group("replace, no flush of the folder", replace, OLD, NEW, "", 0, 30),
    Group("replace, folder flushed", replace, OLD, NEW, "folder", 0, 100),
    Group("replace, file then folder", replace, OLD, NEW, "file folder", 0, 100, False),
    Group("create, folder flushed", create, None, NEW, "folder", 0, 30),
]


def one_round(group, number, folder, image):
    mount = os.path.join(folder, "mount")
    cut = os.path.join(folder, "cut.dmg")
    target = os.path.join(mount, "target")
    marker = os.path.join(mount, "round")
    label = f"{group.name} {number}".encode()

    disk = Disk(image, mount)
    if read(target) is not None:
        os.unlink(target)
    if group.before is not None:
        write(target, group.before)
    write(marker, label)
    disk.detach()

    disk = Disk(image, mount)
    try:
        if read(target) != group.before or read(marker) != label:
            raise RuntimeError("the start of the round was not stored")
        started = time.monotonic()
        group.change(mount, group.first)
        if "file" in group.flushes:
            flush_file(target)
        if "folder" in group.flushes:
            full_flush(mount)
        changed = time.monotonic()
        shutil.copyfile(image, cut)
        copied = time.monotonic()
    finally:
        disk.detach()

    try:
        disk = Disk(cut, readonly=True)
        try:
            checked = run("fsck_apfs", "-n", disk.container, check=False)
        finally:
            disk.detach()
        if checked.returncode != 0:
            words = (checked.stdout + checked.stderr).decode(errors="replace").strip()
            raise Unusable("fsck_apfs: " + " / ".join(words.splitlines()[-3:]))
        disk = Disk(cut, mount, readonly=True)
        try:
            if read(marker) != label:
                raise Unusable("the copy does not hold this round")
            found = read(target)
        finally:
            disk.detach()
    finally:
        os.unlink(cut)
    times = f"change {(changed - started) * 1000:.1f} ms, copy {(copied - changed) * 1000:.0f} ms"
    return found, times


def try_group(group, rounds, folder, image):
    unusable = 0
    seen = {"before": 0, "after": 0, "other": 0}
    for number in range(1, rounds + 1):
        try:
            found, times = one_round(group, number, folder, image)
        except Unusable as problem:
            unusable += 1
            print(f"{group.name}, round {number}: does not count, {problem}", flush=True)
            continue
        kind = (
            "after" if found == group.after else "before" if found == group.before else "other"
        )
        seen[kind] += 1
        print(f"{group.name}, round {number}: {kind}, {times}", flush=True)
    print(f"RESULT {group.name}: {seen}, not counted {unusable} of {rounds}", flush=True)
    enough = unusable <= max(1, rounds // 20)
    if not group.flushes:
        return 1, 0 if enough and seen["before"] * 3 >= rounds * 2 else 1
    missed = seen["before"] + seen["other"]
    return sum(seen.values()) + 1, missed + (0 if enough else 1)


def main():
    options = argparse.ArgumentParser()
    options.add_argument("size", choices=["small", "full"], nargs="?", default="small")
    size = options.parse_args().size
    base = os.path.realpath(os.environ.get("RUNNER_TEMP") or tempfile.gettempdir())
    folder = tempfile.mkdtemp(prefix="folder-flush-", dir=base)
    image = os.path.join(folder, "work.dmg")
    os.mkdir(os.path.join(folder, "mount"))
    ran = failed = 0
    try:
        print(run("sw_vers", "-productVersion").stdout.decode().strip(), flush=True)
        run("hdiutil", "create", "-size", "100m", "-fs", "APFS", "-volname", "Flush",
            "-type", "UDIF", image)
        for group in GROUPS:
            rounds = group.rounds[size]
            if not rounds:
                continue
            checks, misses = try_group(group, rounds, folder, image)
            ran += checks
            failed += misses
            if misses and not group.flushes:
                print("Without a flush the old state did not come back often enough. "
                      "This trial cannot answer the question.", flush=True)
                break
    finally:
        for disk in list(Disk.attached):
            disk.detach()
        shutil.rmtree(folder)
    print(f"CHECKS: {ran} ran, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
