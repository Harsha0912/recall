"""Measure how much CPU, memory, battery and disk the running Recall app uses.

scripts/measure-resources.sh starts this file. Run that, not this, and read
bench/resources/README.md first. Quick reference:

  scripts/measure-resources.sh                       # one hour, the running RecallApp
  scripts/measure-resources.sh --minutes 5 --interval 10 --note "Xcode open"
  scripts/measure-resources.sh --pid 12345
  scripts/measure-resources.sh --app-path build/Recall.app
  scripts/measure-resources.sh --baseline            # same sampling, no app
  scripts/measure-resources.sh --compare RUN.csv BASELINE.csv
  scripts/measure-resources.sh --summarize RUN.csv   # rewrite RUN.md from RUN.csv
  scripts/measure-resources.sh --self-test           # about 30 seconds

Every run writes three files with the same name:
  <name>.csv   one row per sample
  <name>.json  the conditions at the start and at the end
  <name>.md    the summary, which is also printed

Nothing here needs sudo, and nothing here changes the app or its files. The
script only reads numbers that macOS hands out to any program run by the same
user. It never quits, starts or signals any app, Screenpipe included.

Why Python and not bash: the most accurate CPU, memory, thread and energy
numbers come from two small C functions in macOS (proc_pid_rusage and
proc_pidinfo). Python can call them with its built-in ctypes module, and the
repo's speech benchmark (bench/measure.py) already does. Bash would have to
parse `top`, which costs about 0.8 s of CPU per call, as much as the app we
are measuring. The script uses only the standard library and runs on the
/usr/bin/python3 that comes with Xcode's command line tools (Python 3.9).
"""

from __future__ import annotations

import argparse
import csv
import ctypes
import json
import math
import os
import plistlib
import re
import resource
import signal
import statistics
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

# One row per sample. The README in bench/resources explains every column.
CSV_COLUMNS = [
    "time_utc",
    "elapsed_s",
    "interval_s",
    "app_processes",
    "app_cpu_pct_one_core",
    "app_cpu_pct_all_cores",
    "app_rss_mb",
    "app_footprint_mb",
    "app_threads",
    "app_energy_w",
    "system_cpu_pct_all_cores",
    "gpu_util_pct",
    "thermal",
    "screenpipe_running",
    "power_source",
    "battery_pct",
    "battery_state",
    "battery_mah",
    "battery_voltage_mv",
    "battery_amperage_ma",
    "battery_discharge_w",
    "disk_total_mb",
    "disk_database_mb",
    "disk_audio_mb",
    "disk_video_mb",
    "disk_other_mb",
    "sampler_cpu_pct",
]

# The goal from the README: Recall should average under about 10% of one core.
CPU_TARGET_PCT_ONE_CORE = 10.0

# A run shorter than this is a trial. The summary says so in its first line.
README_RUN_MINUTES = 55


# ---------------------------------------------------------------------------
# Reading the kernel's numbers for one process
# ---------------------------------------------------------------------------

libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib")


class RusageInfoV6(ctypes.Structure):
    """The rusage_info_v6 struct from <sys/resource.h>, field for field.

    ctypes needs every field so the offsets line up, even the ones we never
    read. We use the CPU times, the physical footprint, the start time and
    ri_energy_nj, the kernel's own estimate of the energy the process used.
    """

    _fields_ = (
        [("ri_uuid", ctypes.c_uint8 * 16)]
        + [
            (name, ctypes.c_uint64)
            for name in (
                "ri_user_time ri_system_time ri_pkg_idle_wkups ri_interrupt_wkups "
                "ri_pageins ri_wired_size ri_resident_size ri_phys_footprint "
                "ri_proc_start_abstime ri_proc_exit_abstime ri_child_user_time "
                "ri_child_system_time ri_child_pkg_idle_wkups ri_child_interrupt_wkups "
                "ri_child_pageins ri_child_elapsed_abstime ri_diskio_bytesread "
                "ri_diskio_byteswritten ri_cpu_time_qos_default ri_cpu_time_qos_maintenance "
                "ri_cpu_time_qos_background ri_cpu_time_qos_utility ri_cpu_time_qos_legacy "
                "ri_cpu_time_qos_user_initiated ri_cpu_time_qos_user_interactive "
                "ri_billed_system_time ri_serviced_system_time ri_logical_writes "
                "ri_lifetime_max_phys_footprint ri_instructions ri_cycles ri_billed_energy "
                "ri_serviced_energy ri_interval_max_phys_footprint ri_runnable_time ri_flags "
                "ri_user_ptime ri_system_ptime ri_pinstructions ri_pcycles ri_energy_nj "
                "ri_penergy_nj ri_secure_time_in_system ri_secure_ptime_in_system "
                "ri_neural_footprint ri_lifetime_max_neural_footprint "
                "ri_interval_max_neural_footprint"
            ).split()
        ]
        + [("ri_reserved", ctypes.c_uint64 * 9)]
    )


RUSAGE_INFO_V6 = 6


class ProcTaskInfo(ctypes.Structure):
    """The proc_taskinfo struct from <sys/proc_info.h>. We read RSS and threads."""

    _fields_ = [
        (name, ctypes.c_uint64)
        for name in (
            "pti_virtual_size pti_resident_size pti_total_user pti_total_system "
            "pti_threads_user pti_threads_system"
        ).split()
    ] + [
        (name, ctypes.c_int32)
        for name in (
            "pti_policy pti_faults pti_pageins pti_cow_faults pti_messages_sent "
            "pti_messages_received pti_syscalls_mach pti_syscalls_unix pti_csw "
            "pti_threadnum pti_numrunning pti_priority"
        ).split()
    ]


PROC_PIDTASKINFO = 4


class MachTimebaseInfo(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


# The kernel counts CPU time in "mach ticks", not nanoseconds. On Apple
# Silicon one tick is 125/3 ns. mach_timebase_info gives the exact ratio.
_timebase = MachTimebaseInfo()
libsystem.mach_timebase_info(ctypes.byref(_timebase))
TICKS_TO_SECONDS = _timebase.numer / _timebase.denom / 1e9

libsystem.mach_absolute_time.restype = ctypes.c_uint64


def mach_now() -> int:
    """The kernel clock, in the same ticks as a process's start time."""
    return libsystem.mach_absolute_time()


class ProcessReading:
    """What the kernel says about one process at one moment."""

    def __init__(self, pid: int, rusage: RusageInfoV6, task: ProcTaskInfo):
        self.pid = pid
        # Total CPU time since the process started, user plus system.
        self.cpu_seconds = (rusage.ri_user_time + rusage.ri_system_time) * TICKS_TO_SECONDS
        # The start time tells two processes with the same pid apart.
        self.started_at_ticks = rusage.ri_proc_start_abstime
        self.footprint_bytes = rusage.ri_phys_footprint
        self.energy_joules = rusage.ri_energy_nj / 1e9
        self.rss_bytes = task.pti_resident_size
        self.threads = task.pti_threadnum


def read_process(pid: int) -> ProcessReading | None:
    """Read one process, or None if it is gone or belongs to another user."""
    rusage = RusageInfoV6()
    if libproc.proc_pid_rusage(pid, RUSAGE_INFO_V6, ctypes.byref(rusage)) != 0:
        return None
    task = ProcTaskInfo()
    size = ctypes.sizeof(task)
    if libproc.proc_pidinfo(pid, PROC_PIDTASKINFO, 0, ctypes.byref(task), size) != size:
        return None
    return ProcessReading(pid, rusage, task)


# ---------------------------------------------------------------------------
# Reading the whole machine's CPU load
# ---------------------------------------------------------------------------


class HostCpuLoadInfo(ctypes.Structure):
    """host_cpu_load_info: ticks spent in user, system, idle and nice, all cores."""

    _fields_ = [("ticks", ctypes.c_uint32 * 4)]


HOST_CPU_LOAD_INFO = 3
libsystem.mach_host_self.restype = ctypes.c_uint32
_host = libsystem.mach_host_self()


def system_cpu_ticks() -> tuple[int, int]:
    """Return (busy ticks, total ticks) summed over every core since boot.

    These only mean something as a difference between two readings. `top -l 1`
    would give the same number, but it lists every process on the Mac to do
    it, which costs far more CPU than this one call.
    """
    info = HostCpuLoadInfo()
    count = ctypes.c_uint32(4)
    libsystem.host_statistics(_host, HOST_CPU_LOAD_INFO, ctypes.byref(info), ctypes.byref(count))
    user, system, idle, nice = info.ticks
    return user + system + nice, user + system + idle + nice


# ---------------------------------------------------------------------------
# Small helpers that run built-in commands
# ---------------------------------------------------------------------------


def run(command: list[str], timeout: float = 10) -> str:
    """Run a command and return its output, or "" if it fails or is missing."""
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return result.stdout


def child_pids(pid: int) -> list[int]:
    """Direct children of a process, from libproc's proc_listchildpids.

    `ps -A` would give the same answer, but it reads every process on the
    Mac and costs about 15 ms of CPU per sample. This asks for one process.
    """
    buffer = (ctypes.c_int * 1024)()
    count = libproc.proc_listchildpids(pid, buffer, ctypes.sizeof(buffer))
    return [p for p in buffer[: max(0, count)] if p > 0]


def process_tree(root_pid: int) -> list[int]:
    """The root pid and every process below it (children, grandchildren...).

    Helpers such as model runners count toward the app.
    """
    tree, waiting = [], [root_pid]
    while waiting:
        pid = waiting.pop()
        tree.append(pid)
        waiting.extend(child_pids(pid))
    return tree


def screenpipe_running() -> bool:
    """True if any process name contains "screenpipe", ignoring case.

    Same check as bench/conditions.py. Screenpipe records the screen all day
    and uses a lot of CPU, so it skews the system and battery numbers.
    """
    return subprocess.run(["pgrep", "-i", "screenpipe"], capture_output=True).returncode == 0


def ioreg_fields(text: str) -> dict[str, str]:
    """Turn `"Key" = value` lines from ioreg into a dict. The first key wins."""
    fields: dict[str, str] = {}
    for match in re.finditer(r'^\s*"(\w+)" = (.+)$', text, re.MULTILINE):
        fields.setdefault(match.group(1), match.group(2).strip())
    return fields


def signed(value: str | None) -> int | None:
    """ioreg prints negative currents as huge unsigned 64-bit numbers."""
    if value is None or not value.lstrip("-").isdigit():
        return None
    number = int(value)
    return number - 2**64 if number >= 2**63 else number


def read_battery() -> dict:
    """Battery state from `pmset -g batt` and `ioreg -rn AppleSmartBattery`.

    pmset gives the power source and a whole-number percent. ioreg gives the
    charge in mAh, the voltage and the current, which are far finer. A Mac
    with no battery returns blanks.
    """
    pmset = run(["pmset", "-g", "batt"])
    source = re.search(r"drawing from '([^']+)'", pmset)
    # -InternalBattery-0 (id=1234)	74%; discharging; 3:12 remaining present: true
    line = re.search(r"(\d+)%; ([^;]+);", pmset)
    # The battery gauge refreshes these fields about once a minute, so several
    # 10 s samples in a row often repeat the same values. Over an hour that
    # still gives about 60 independent readings.
    fields = ioreg_fields(run(["ioreg", "-rn", "AppleSmartBattery", "-w0"]))
    voltage_mv = signed(fields.get("Voltage"))
    # InstantAmperage is the current right now. Amperage is a short average.
    # Both are negative while the battery drains.
    amperage_ma = signed(fields.get("InstantAmperage", fields.get("Amperage")))
    discharge_w = None
    if voltage_mv is not None and amperage_ma is not None:
        # Adding 0.0 turns -0.0 (no current at all) into a plain 0.0.
        discharge_w = -(voltage_mv / 1000) * (amperage_ma / 1000) + 0.0
    return {
        "power_source": source.group(1) if source else "unknown",
        "battery_pct": int(line.group(1)) if line else None,
        "battery_state": line.group(2).strip() if line else "no battery",
        # On Apple Silicon CurrentCapacity is a percent; the raw field is mAh.
        "battery_mah": signed(fields.get("AppleRawCurrentCapacity")),
        "battery_voltage_mv": voltage_mv,
        "battery_amperage_ma": amperage_ma,
        "battery_discharge_w": discharge_w,
        "max_mah": signed(fields.get("AppleRawMaxCapacity")),
        "design_mah": signed(fields.get("DesignCapacity")),
        "cycle_count": signed(fields.get("CycleCount")),
        "external_connected": fields.get("ExternalConnected"),
        "is_charging": fields.get("IsCharging"),
    }


def gpu_utilization() -> int | None:
    """GPU busy percent from the graphics driver, the number Activity Monitor uses.

    It is for the whole Mac. Recall does no GPU work itself, so a high value
    means something else was busy during that sample.
    """
    text = run(["ioreg", "-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"])
    match = re.search(r'"Device Utilization %"=(\d+)', text)
    return int(match.group(1)) if match else None


def thermal_state() -> str:
    """"ok", or what `pmset -g therm` reports when macOS slows the chip down."""
    text = run(["pmset", "-g", "therm"])
    limit = re.search(r"CPU_Speed_Limit\s*=\s*(\d+)", text)
    if limit and int(limit.group(1)) < 100:
        return f"cpu speed limit {limit.group(1)}%"
    level = re.search(r"[Tt]hermal warning level set to (\d+)", text)
    if level and level.group(1) != "0":
        return f"thermal warning {level.group(1)}"
    return "ok"


def disk_usage_kb(data_dir: Path) -> dict[str, int]:
    """Size on disk of the data folder, split by kind, in kilobytes.

    `du -sk` reads only file sizes, never contents. The kinds follow the app's
    layout: the database files at the top, media/audio, media/video, and
    everything else (app-status.json, config.json, models).
    """
    if not data_dir.is_dir():
        return {"total": 0, "database": 0, "audio": 0, "video": 0, "other": 0}
    database_files = sorted(
        p for p in data_dir.iterdir() if re.search(r"\.db(-wal|-shm)?$", p.name)
    )
    kind_of = {str(data_dir): "total"}
    kind_of.update({str(p): "database" for p in database_files})
    for kind in ("audio", "video"):
        if (data_dir / "media" / kind).is_dir():
            kind_of[str(data_dir / "media" / kind)] = kind
    # One du call for every path. It prints "<kilobytes>\t<path>" per path.
    sizes = {"total": 0, "database": 0, "audio": 0, "video": 0}
    for line in run(["du", "-sk", *kind_of]).splitlines():
        kilobytes, _, path = line.partition("\t")
        if path in kind_of and kilobytes.isdigit():
            sizes[kind_of[path]] += int(kilobytes)
    sizes["other"] = max(0, sizes["total"] - sizes["database"] - sizes["audio"] - sizes["video"])
    return sizes


# ---------------------------------------------------------------------------
# Conditions: what the Mac was doing at the start and the end
# ---------------------------------------------------------------------------


def sysctl(name: str) -> str:
    return run(["sysctl", "-n", name]).strip()


def displays() -> list[str]:
    """One line per display, such as "Color LCD 2056 x 1329 @ 120.00Hz"."""
    try:
        data = json.loads(run(["system_profiler", "SPDisplaysDataType", "-json"], timeout=30))
    except ValueError:
        return []
    lines = []
    for gpu in data.get("SPDisplaysDataType", []):
        for screen in gpu.get("spdisplays_ndrvs", []):
            name = screen.get("_name", "display")
            looks_like = screen.get("_spdisplays_resolution", "?")
            pixels = screen.get("_spdisplays_pixels", "?")
            lines.append(f"{name} {looks_like} ({pixels} pixels)")
    return lines


def power_mode() -> str:
    """Low Power Mode or the High Power setting, from `pmset -g`."""
    text = run(["pmset", "-g"])
    low = re.search(r"lowpowermode\s+(\d)", text)
    mode = re.search(r"\bpowermode\s+(\d)", text)
    if low:
        return "low power mode on" if low.group(1) == "1" else "low power mode off"
    if mode:
        return {"0": "automatic", "1": "low power", "2": "high power"}.get(mode.group(1), mode.group(1))
    return "unknown"


def bundle_of(executable: str | None) -> Path | None:
    """The .app folder that holds an executable path, if there is one."""
    if not executable:
        return None
    for parent in Path(executable).parents:
        if parent.suffix == ".app":
            return parent
    return None


def app_version(bundle: Path | None) -> str:
    try:
        with open(bundle / "Contents" / "Info.plist", "rb") as handle:
            info = plistlib.load(handle)
    except (OSError, TypeError, plistlib.InvalidFileException):
        return "unknown"
    return f"{info.get('CFBundleShortVersionString', '?')} (build {info.get('CFBundleVersion', '?')})"


def recall_status(bundle: Path | None, data_dir: Path) -> list[str]:
    """Output of `recall status` from inside the app bundle, or why it is missing.

    `recall status` only reads: its own code promises it creates no folder,
    file or Keychain key. Today it reports the app's state and Accessibility,
    not which sources are on. When it gains that, it shows up here unchanged.
    """
    if bundle is None:
        return ["not available: the app is not inside a .app bundle"]
    cli = bundle / "Contents" / "MacOS" / "recall"
    if not cli.exists():
        return [f"not available: {cli} does not exist"]
    try:
        result = subprocess.run(
            [str(cli), "status", "--data-dir", str(data_dir)],
            capture_output=True,
            text=True,
            timeout=20,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        return [f"not available: {error}"]
    lines = [line for line in result.stdout.splitlines() if line.strip()]
    if result.returncode != 0:
        lines.append(f"(exit code {result.returncode}: {result.stderr.strip()[:200]})")
    return lines


def conditions(target: dict, data_dir: Path, note: str, with_status: bool) -> dict:
    """Everything a reader needs to judge a run, read once at the start and end."""
    memory_gb = int(sysctl("hw.memsize") or 0) / 1024**3
    battery = read_battery()
    bundle = bundle_of(target.get("executable"))
    return {
        "time_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "machine": sysctl("hw.model"),
        "chip": sysctl("machdep.cpu.brand_string"),
        "memory_gb": round(memory_gb),
        "cpu_cores": int(sysctl("hw.ncpu") or 0),
        "macos": (
            run(["sw_vers", "-productVersion"]).strip()
            + " (" + run(["sw_vers", "-buildVersion"]).strip() + ")"
        ),
        "power_source": battery["power_source"],
        "battery": battery,
        "power_mode": power_mode(),
        "thermal": thermal_state(),
        "screenpipe_running": screenpipe_running(),
        "recall_running": subprocess.run(["pgrep", "-x", "RecallApp"], capture_output=True).returncode == 0,
        "app_pid": target.get("pid"),
        "app_path": str(bundle or target.get("executable") or ""),
        "app_version": app_version(bundle) if bundle else "unknown",
        "recall_status": recall_status(bundle, data_dir) if with_status else ["skipped (--no-status)"],
        "displays": displays(),
        "data_dir": str(data_dir),
        "note": note,
    }


# ---------------------------------------------------------------------------
# Finding the app
# ---------------------------------------------------------------------------


def executable_of(pid: int) -> str | None:
    """Full path of the program a process runs, from `ps -o comm=`."""
    path = run(["ps", "-o", "comm=", "-p", str(pid)]).strip()
    return path or None


def find_target(args: argparse.Namespace) -> dict:
    """Work out which process to watch. Exits with a clear message if none."""
    if args.pid:
        if read_process(args.pid) is None:
            sys.exit(f"No process {args.pid} that this user can read.")
        return {"pid": args.pid, "executable": executable_of(args.pid)}

    if args.app_path:
        bundle = Path(args.app_path).expanduser().resolve()
        matches = []
        for line in run(["ps", "-A", "-o", "pid=,comm="]).splitlines():
            pid, _, path = line.strip().partition(" ")
            if path.strip().startswith(str(bundle) + "/Contents/MacOS/"):
                matches.append((int(pid), path.strip()))
        # The bundle also holds the `recall` CLI. Prefer the app itself.
        apps = [m for m in matches if m[1].endswith("/RecallApp")] or matches
        if not apps:
            sys.exit(f"Nothing from {bundle} is running. Start the app yourself, then run this again.")
        return {"pid": apps[0][0], "executable": apps[0][1]}

    pids = [int(p) for p in run(["pgrep", "-x", "RecallApp"]).split()]
    if not pids:
        sys.exit("RecallApp is not running. Start it yourself (open build/Recall.app), "
                 "or use --baseline to measure the Mac without it.")
    if len(pids) > 1:
        sys.exit(f"More than one RecallApp is running ({', '.join(map(str, pids))}). "
                 "Pick one with --pid.")
    return {"pid": pids[0], "executable": executable_of(pids[0])}


# ---------------------------------------------------------------------------
# Sampling
# ---------------------------------------------------------------------------


def own_cpu_seconds() -> float:
    """CPU time this script and the commands it ran (ps, du, ioreg...) used."""
    me = resource.getrusage(resource.RUSAGE_SELF)
    kids = resource.getrusage(resource.RUSAGE_CHILDREN)
    return me.ru_utime + me.ru_stime + kids.ru_utime + kids.ru_stime


def read_tree(root_pid: int) -> dict[int, ProcessReading] | None:
    """Read every process in the app's tree, or None once the app itself is gone."""
    readings = {}
    for pid in process_tree(root_pid):
        reading = read_process(pid)
        if reading is not None:
            readings[pid] = reading
    return readings if root_pid in readings else None


def used_since(now: dict[int, ProcessReading], before: dict[int, ProcessReading],
               before_ticks: int, attribute: str) -> float:
    """How much CPU time (or energy) the tree used between two readings.

    The kernel keeps a running total per process, so the difference between
    two totals is what was used in between. A helper that started after the
    earlier reading counts in full. A helper that exited in between takes its
    last slice with it, which under-counts by at most one interval of it.
    """
    used = 0.0
    for pid, reading in now.items():
        earlier = before.get(pid)
        if earlier is not None and earlier.started_at_ticks == reading.started_at_ticks:
            used += getattr(reading, attribute) - getattr(earlier, attribute)
        elif reading.started_at_ticks >= before_ticks:
            used += getattr(reading, attribute)
    return used


class StopSampling(Exception):
    """Raised by Ctrl-C or `kill` so the run ends with a summary."""


def handle_stop_signal(signum, frame):
    raise StopSampling(signal.Signals(signum).name)


def sample_loop(target: dict | None, data_dir: Path, minutes: float, interval: float,
                csv_path: Path, cpu_cores: int) -> str:
    """Write one CSV row every `interval` seconds. Returns why it stopped.

    CPU percent is "CPU seconds used during the interval divided by the
    interval's length". 100% means one core busy for the whole interval, so a
    Mac with 18 cores can show up to 1800%. The _all_cores columns divide by
    the core count instead, so 100% there means every core was busy.

    We never use the %CPU column of `ps` or the first sample of `top`. `ps`
    reports a decaying average over the last minute or so, and top's first
    sample counts from when the process started. Differences between two
    readings of the kernel's running totals avoid both problems.
    """
    root_pid = target["pid"] if target else None
    signal.signal(signal.SIGINT, handle_stop_signal)
    signal.signal(signal.SIGTERM, handle_stop_signal)

    # The zero point. The first row covers the time from here to its sample.
    started = time.monotonic()
    previous_time = started
    previous_ticks = mach_now()
    previous_tree = read_tree(root_pid) if root_pid else {}
    previous_busy, previous_total = system_cpu_ticks()
    previous_own = own_cpu_seconds()

    stop_reason = "finished"
    with open(csv_path, "w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=CSV_COLUMNS)
        writer.writeheader()
        handle.flush()
        # Return after the header, so the summary still has a file to read.
        if root_pid and previous_tree is None:
            return "the app was gone before the first sample"
        sample_number = 0
        try:
            while True:
                sample_number += 1
                due = started + sample_number * interval
                if due - started > minutes * 60 + 0.5:
                    break
                time.sleep(max(0.0, due - time.monotonic()))

                now = time.monotonic()
                now_ticks = mach_now()
                seconds = now - previous_time
                tree = read_tree(root_pid) if root_pid else {}
                if tree is None:
                    stop_reason = f"the app quit after {round((now - started) / 60, 1)} minutes"
                    break
                busy, total = system_cpu_ticks()
                battery = read_battery()
                disk = disk_usage_kb(data_dir)

                row = {
                    "time_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                    "elapsed_s": round(now - started, 1),
                    "interval_s": round(seconds, 2),
                    "gpu_util_pct": gpu_utilization(),
                    "thermal": thermal_state(),
                    "screenpipe_running": screenpipe_running(),
                    "system_cpu_pct_all_cores": round(
                        100 * (busy - previous_busy) / max(1, total - previous_total), 2),
                }
                if root_pid:
                    cpu = used_since(tree, previous_tree, previous_ticks, "cpu_seconds")
                    energy = used_since(tree, previous_tree, previous_ticks, "energy_joules")
                    row.update({
                        "app_processes": len(tree),
                        "app_cpu_pct_one_core": round(100 * cpu / seconds, 2),
                        "app_cpu_pct_all_cores": round(100 * cpu / seconds / cpu_cores, 3),
                        "app_rss_mb": round(sum(r.rss_bytes for r in tree.values()) / 1e6, 1),
                        "app_footprint_mb": round(sum(r.footprint_bytes for r in tree.values()) / 1e6, 1),
                        "app_threads": sum(r.threads for r in tree.values()),
                        "app_energy_w": round(energy / seconds, 4),
                    })
                for key in ("power_source", "battery_pct", "battery_state", "battery_mah",
                            "battery_voltage_mv", "battery_amperage_ma"):
                    row[key] = battery[key]
                if battery["battery_discharge_w"] is not None:
                    row["battery_discharge_w"] = round(battery["battery_discharge_w"], 3)
                for kind in ("total", "database", "audio", "video", "other"):
                    row[f"disk_{kind}_mb"] = round(disk[kind] * 1024 / 1e6, 2)
                # Measured last, so it includes everything this sample cost.
                own = own_cpu_seconds()
                row["sampler_cpu_pct"] = round(100 * (own - previous_own) / seconds, 2)

                writer.writerow(row)
                handle.flush()
                print(progress_line(row), flush=True)

                previous_time, previous_ticks, previous_tree = now, now_ticks, tree
                previous_busy, previous_total, previous_own = busy, total, own
        except StopSampling as stop:
            stop_reason = f"stopped by {stop} after {round((time.monotonic() - started) / 60, 1)} minutes"
    return stop_reason


def progress_line(row: dict) -> str:
    parts = [row["time_utc"][11:19]]
    if row.get("app_cpu_pct_one_core") is not None:
        parts.append(f"app {row['app_cpu_pct_one_core']:.1f}% of a core, "
                     f"{row['app_footprint_mb']} MB")
    parts.append(f"system {row['system_cpu_pct_all_cores']:.0f}% of all cores")
    if row.get("battery_pct") is not None:
        parts.append(f"battery {row['battery_pct']}% {row['battery_state']}")
    parts.append(f"data {row['disk_total_mb']} MB")
    return "  ".join(parts)


# ---------------------------------------------------------------------------
# Summary math
# ---------------------------------------------------------------------------


def number(value: str | None) -> float | None:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except ValueError:
        return None


def column(rows: list[dict], name: str) -> list[float]:
    return [v for v in (number(row.get(name)) for row in rows) if v is not None]


def percentile(values: list[float], fraction: float) -> float:
    """Nearest-rank percentile: the smallest value that `fraction` of samples
    are at or below. With 360 samples, p95 is the 342nd smallest."""
    ordered = sorted(values)
    return ordered[max(0, math.ceil(fraction * len(ordered)) - 1)]


def spread(rows: list[dict], name: str) -> dict | None:
    """Average, median, p95 and max of one column.

    The average weights each sample by the seconds it covers, so it equals
    total CPU seconds divided by total seconds even if a sample came late.
    """
    pairs = [(number(r.get(name)), number(r.get("interval_s"))) for r in rows]
    pairs = [(v, w) for v, w in pairs if v is not None and w]
    if not pairs:
        return None
    values = [v for v, _ in pairs]
    return {
        "average": sum(v * w for v, w in pairs) / sum(w for _, w in pairs),
        "median": statistics.median(values),
        "p95": percentile(values, 0.95),
        "max": max(values),
    }


def per_hour(rows: list[dict], name: str) -> float | None:
    """Change in a column from the first to the last sample, scaled to one hour."""
    points = [(number(r.get("elapsed_s")), number(r.get(name))) for r in rows]
    points = [(t, v) for t, v in points if t is not None and v is not None]
    if len(points) < 2 or points[-1][0] <= points[0][0]:
        return None
    hours = (points[-1][0] - points[0][0]) / 3600
    return (points[-1][1] - points[0][1]) / hours


def summarize(rows: list[dict], start: dict, end: dict) -> dict:
    """All the numbers the summary prints, as plain values (tests check these)."""
    elapsed = number(rows[-1]["elapsed_s"]) if rows else 0.0
    on_battery = [r for r in rows if r.get("power_source") == "Battery Power"]
    battery_ok = bool(rows) and len(on_battery) == len(rows)
    summary = {
        "samples": len(rows),
        "minutes": round((elapsed or 0) / 60, 1),
        "mode": start.get("mode", "app"),
        "app_cpu_one_core": spread(rows, "app_cpu_pct_one_core"),
        "app_cpu_all_cores": spread(rows, "app_cpu_pct_all_cores"),
        "app_footprint_mb": spread(rows, "app_footprint_mb"),
        "app_rss_mb": spread(rows, "app_rss_mb"),
        "app_threads": spread(rows, "app_threads"),
        "app_energy_w": spread(rows, "app_energy_w"),
        "app_processes_max": max(column(rows, "app_processes"), default=None),
        "system_cpu_all_cores": spread(rows, "system_cpu_pct_all_cores"),
        "gpu_util": spread(rows, "gpu_util_pct"),
        "sampler_cpu_one_core": spread(rows, "sampler_cpu_pct"),
        "screenpipe_samples": sum(1 for r in rows if r.get("screenpipe_running") == "True"),
        "throttled_samples": sum(1 for r in rows if r.get("thermal") not in (None, "", "ok")),
        "disk_mb_per_hour": {
            kind: per_hour(rows, f"disk_{kind}_mb")
            for kind in ("total", "database", "audio", "video", "other")
        },
        "disk_start_mb": number(rows[0]["disk_total_mb"]) if rows else None,
        "disk_end_mb": number(rows[-1]["disk_total_mb"]) if rows else None,
        "battery_measurable": battery_ok,
        "battery_samples_on_ac": len(rows) - len(on_battery),
        "battery_mah_per_hour": None,
        "battery_pct_per_hour": None,
        "battery_discharge_w": None,
    }
    if battery_ok:
        mah = per_hour(rows, "battery_mah")
        pct = per_hour(rows, "battery_pct")
        # per_hour gives the change, which is negative while draining. 0.0 minus
        # it, rather than a plain minus sign, keeps "no change" from printing as -0.0.
        summary["battery_mah_per_hour"] = 0.0 - mah if mah is not None else None
        summary["battery_pct_per_hour"] = 0.0 - pct if pct is not None else None
        summary["battery_discharge_w"] = spread(rows, "battery_discharge_w")
    cpu = summary["app_cpu_one_core"]
    summary["under_cpu_target"] = cpu["average"] < CPU_TARGET_PCT_ONE_CORE if cpu else None
    return summary


# ---------------------------------------------------------------------------
# Writing the summary
# ---------------------------------------------------------------------------


def fmt(value, digits: int = 1, unit: str = "") -> str:
    if value is None:
        return "n/a"
    return f"{value:.{digits}f}{unit}"


def spread_row(label: str, values: dict | None, digits: int = 1, unit: str = "") -> str:
    if values is None:
        return f"| {label} | n/a | n/a | n/a | n/a |"
    return (f"| {label} | {fmt(values['average'], digits, unit)} | {fmt(values['median'], digits, unit)} "
            f"| {fmt(values['p95'], digits, unit)} | {fmt(values['max'], digits, unit)} |")


def conditions_lines(label: str, state: dict) -> list[str]:
    if not state:
        return [f"- {label}: not recorded"]
    battery = state.get("battery", {})
    lines = [
        f"- {label} ({state.get('time_utc', '?')}): {state.get('power_source', '?')}, battery "
        f"{battery.get('battery_pct', '?')}% {battery.get('battery_state', '')}, "
        f"power mode {state.get('power_mode', '?')}, thermal {state.get('thermal', '?')}, "
        f"Screenpipe {'running' if state.get('screenpipe_running') else 'not running'}",
    ]
    for line in state.get("recall_status", []):
        lines.append(f"  - recall status: {line}")
    return lines


def render_markdown(summary: dict, start: dict, end: dict, csv_name: str) -> str:
    baseline = summary["mode"] == "baseline"
    title = "Baseline run, Recall not measured" if baseline else "Recall resource run"
    out = [f"# {title}: {csv_name}", ""]

    if summary["minutes"] < README_RUN_MINUTES:
        out += [f"Short trial ({summary['minutes']} minutes). Use it to check the tool, "
                "not as README numbers. Those need a run of an hour.", ""]
    if baseline and start.get("recall_running"):
        out += ["RecallApp was running during this baseline, so it is not a clean baseline.", ""]
    if start.get("stop_reason") and not start["stop_reason"].startswith("finished"):
        out += [f"The run ended early: {start['stop_reason']}.", ""]

    out += ["## Conditions", "",
            f"- Machine: {start.get('chip', '?')} ({start.get('machine', '?')}), "
            f"{start.get('memory_gb', '?')} GB, {start.get('cpu_cores', '?')} cores, "
            f"macOS {start.get('macos', '?')}",
            f"- Displays: {len(start.get('displays', []))}: {'; '.join(start.get('displays', [])) or 'unknown'}"]
    if not baseline:
        out.append(f"- App: {start.get('app_path') or '?'}, version {start.get('app_version', '?')}, "
                   f"pid {start.get('app_pid', '?')}, up to {fmt(summary['app_processes_max'], 0)} "
                   "processes in its tree")
    out += [f"- Data folder: {start.get('data_dir', '?')}",
            f"- Samples: {summary['samples']} over {summary['minutes']} minutes, "
            f"every {start.get('interval_s', '?')} s",
            f"- Note: {start.get('note') or 'none'}"]
    out += conditions_lines("Start", start)
    out += conditions_lines("End", end)
    if summary["screenpipe_samples"]:
        out.append(f"- Screenpipe was running in {summary['screenpipe_samples']} of "
                   f"{summary['samples']} samples, so system and battery numbers include it.")
    if summary["throttled_samples"]:
        out.append(f"- macOS limited the chip's speed in {summary['throttled_samples']} samples.")
    out.append("")

    if not baseline:
        cpu = summary["app_cpu_one_core"]
        verdict = ("n/a" if cpu is None else
                   f"{'yes' if summary['under_cpu_target'] else 'no'}, average "
                   f"{cpu['average']:.2f}% of one core")
        out += [f"Average CPU under {CPU_TARGET_PCT_ONE_CORE:.0f}% of one core: {verdict}.", ""]

    out += ["## CPU and memory", "",
            "100% of one core means one core busy all the time. \"All cores\" divides by "
            f"the {start.get('cpu_cores', '?')} cores, so 100% there means the whole chip was busy.", "",
            "| Measure | Average | Median | p95 | Max |", "| --- | --- | --- | --- | --- |"]
    if not baseline:
        out += [spread_row("App CPU, % of one core", summary["app_cpu_one_core"], 2),
                spread_row("App CPU, % of all cores", summary["app_cpu_all_cores"], 3),
                spread_row("App physical footprint, MB", summary["app_footprint_mb"]),
                spread_row("App resident memory (RSS), MB", summary["app_rss_mb"]),
                spread_row("App threads", summary["app_threads"], 0),
                spread_row("App energy, W (macOS estimate)", summary["app_energy_w"], 3)]
    out += [spread_row("Whole Mac CPU, % of all cores", summary["system_cpu_all_cores"]),
            spread_row("Whole Mac GPU busy, %", summary["gpu_util"], 0),
            spread_row("This script's CPU, % of one core", summary["sampler_cpu_one_core"], 2),
            ""]

    disk = summary["disk_mb_per_hour"]
    out += ["## Disk", "",
            f"Data folder {fmt(summary['disk_start_mb'], 1)} MB at the first sample, "
            f"{fmt(summary['disk_end_mb'], 1)} MB at the last.", "",
            "| Kind | MB per hour |", "| --- | --- |"]
    for kind in ("total", "database", "audio", "video", "other"):
        out.append(f"| {kind} | {fmt(disk[kind], 1)} |")
    out.append("")

    out += ["## Battery", ""]
    if summary["battery_measurable"]:
        watts = summary["battery_discharge_w"]
        out += [f"- Drain: {fmt(summary['battery_mah_per_hour'], 0)} mAh per hour, "
                f"{fmt(summary['battery_pct_per_hour'], 1)}% per hour",
                f"- Average power out of the battery: {fmt(watts['average'] if watts else None, 2)} W",
                "- This is the whole Mac's drain, not Recall's share. To get Recall's share, "
                "run --baseline under the same conditions with Recall quit, then --compare.",
                "- Percent comes from pmset in whole numbers, so on a short run it is coarse. "
                "mAh is finer."]
    else:
        last = end.get("battery") or start.get("battery") or {}
        out += [f"Battery drain cannot be measured on this run: the Mac was on AC power for "
                f"{summary['battery_samples_on_ac']} of {summary['samples']} samples. On AC "
                "the charger feeds the Mac and the battery charges or holds its level, so its "
                "drain says nothing about Recall. Unplug for the whole run to measure it.", "",
                "Battery fields at the end of the run (ioreg AppleSmartBattery):", "",
                f"- AppleRawCurrentCapacity {last.get('battery_mah')} mAh of AppleRawMaxCapacity "
                f"{last.get('max_mah')} mAh (DesignCapacity {last.get('design_mah')}, "
                f"{last.get('cycle_count')} cycles)",
                f"- Voltage {last.get('battery_voltage_mv')} mV, InstantAmperage "
                f"{last.get('battery_amperage_ma')} mA, ExternalConnected "
                f"{last.get('external_connected')}, IsCharging {last.get('is_charging')}"]
    out.append("")

    if not baseline:
        cpu = summary["app_cpu_one_core"]
        footprint = summary["app_footprint_mb"]
        tier = "heavy" if (start.get("memory_gb") or 0) >= 16 else "light"
        chip = (start.get("chip") or "?").replace("Apple ", "")
        out += ["## README row", "",
                "Paste into the table under \"CPU, memory, battery and disk\". This run fills the "
                "capturing column. Take the idle column from a run while nobody uses the Mac.", "",
                "```",
                f"| {chip}, {start.get('memory_gb', '?')} GB | {tier} | TBD "
                f"| {fmt(cpu['average'] if cpu else None, 1)}% of one core (p95 {fmt(cpu['p95'] if cpu else None, 1)}%) "
                f"| {fmt(footprint['average'] if footprint else None, 0)} MB "
                f"(peak {fmt(footprint['max'] if footprint else None, 0)}) "
                f"| {fmt(disk['total'], 1)} MB |",
                "```", ""]
        if summary["battery_measurable"]:
            out += [f"Battery for the same run, whole Mac: {fmt(summary['battery_pct_per_hour'], 1)}% "
                    f"and {fmt(summary['battery_mah_per_hour'], 0)} mAh per hour.", ""]
    return "\n".join(out)


def read_run(csv_path: Path) -> tuple[list[dict], dict, dict]:
    with open(csv_path, newline="") as handle:
        rows = list(csv.DictReader(handle))
    meta_path = csv_path.with_suffix(".json")
    meta = json.loads(meta_path.read_text()) if meta_path.exists() else {}
    return rows, meta.get("start", {}), meta.get("end", {})


def write_summary(csv_path: Path) -> str:
    rows, start, end = read_run(csv_path)
    text = render_markdown(summarize(rows, start, end), start, end, csv_path.name)
    csv_path.with_suffix(".md").write_text(text)
    return text


def compare(path_a: Path, path_b: Path) -> str:
    """Side by side summary of two runs. A minus B is the app's share if B is
    a baseline taken under the same conditions."""
    a_rows, a_start, a_end = read_run(path_a)
    b_rows, b_start, b_end = read_run(path_b)
    a = summarize(a_rows, a_start, a_end)
    b = summarize(b_rows, b_start, b_end)

    def avg(values):
        return values["average"] if values else None

    def diff(x, y):
        return None if x is None or y is None else x - y

    measures = [
        ("Whole Mac CPU, % of all cores", avg(a["system_cpu_all_cores"]), avg(b["system_cpu_all_cores"]), 2),
        ("Whole Mac GPU busy, %", avg(a["gpu_util"]), avg(b["gpu_util"]), 1),
        ("Battery power, W", avg(a["battery_discharge_w"]), avg(b["battery_discharge_w"]), 2),
        ("Battery, mAh per hour", a["battery_mah_per_hour"], b["battery_mah_per_hour"], 0),
        ("Battery, % per hour", a["battery_pct_per_hour"], b["battery_pct_per_hour"], 1),
        ("Data folder, MB per hour", a["disk_mb_per_hour"]["total"], b["disk_mb_per_hour"]["total"], 1),
        ("App CPU, % of one core", avg(a["app_cpu_one_core"]), avg(b["app_cpu_one_core"]), 2),
    ]
    out = [f"# Compare {path_a.name} (A) with {path_b.name} (B)", "",
           f"- A: {a['mode']} run, {a['minutes']} minutes, {a_start.get('power_source', '?')}, "
           f"Screenpipe in {a['screenpipe_samples']} of {a['samples']} samples. Note: {a_start.get('note') or 'none'}",
           f"- B: {b['mode']} run, {b['minutes']} minutes, {b_start.get('power_source', '?')}, "
           f"Screenpipe in {b['screenpipe_samples']} of {b['samples']} samples. Note: {b_start.get('note') or 'none'}",
           "", "| Measure | A | B | A minus B |", "| --- | --- | --- | --- |"]
    for label, x, y, digits in measures:
        out.append(f"| {label} | {fmt(x, digits)} | {fmt(y, digits)} | {fmt(diff(x, y), digits)} |")
    out += ["", "If B is a baseline with Recall quit, taken on battery with the same apps open "
            "and the same screen brightness, A minus B estimates what Recall costs. Two runs "
            "never see exactly the same background work, so treat a small difference as noise."]
    if not (a["battery_measurable"] and b["battery_measurable"]):
        out.append("At least one run was on AC power, so the battery rows cannot be compared.")
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------


def slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def default_out(baseline: bool) -> Path:
    """bench/resources/<date>-<machine>[-baseline].csv, never overwriting a run."""
    memory_gb = round(int(sysctl("hw.memsize") or 0) / 1024**3)
    machine = slug(f"{sysctl('machdep.cpu.brand_string').replace('Apple ', '')} {memory_gb}gb")
    stem = f"{datetime.now().strftime('%Y-%m-%d')}-{machine}" + ("-baseline" if baseline else "")
    path = REPO_ROOT / "bench" / "resources" / f"{stem}.csv"
    counter = 2
    while path.exists():
        path = path.with_name(f"{stem}-{counter}.csv")
        counter += 1
    return path


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="measure-resources.sh",
        description="Measure Recall's CPU, memory, battery and disk use. See bench/resources/README.md.",
    )
    parser.add_argument("--minutes", type=float, default=60, help="how long to measure (default 60)")
    parser.add_argument("--interval", type=float, default=10, help="seconds between samples (default 10)")
    which = parser.add_mutually_exclusive_group()
    which.add_argument("--pid", type=int, help="measure this process and its children")
    which.add_argument("--app-path", help="measure the running app from this .app bundle")
    which.add_argument("--baseline", action="store_true",
                       help="sample the Mac with no app, for comparing against a normal run")
    parser.add_argument("--data-dir", help="Recall's data folder (default RECALL_DATA_DIR, then ~/Recall)")
    parser.add_argument("--out", help="CSV path (default bench/resources/<date>-<machine>.csv)")
    parser.add_argument("--note", default="", help="free text saved with the run, such as what else was open")
    parser.add_argument("--no-status", action="store_true", help="do not run `recall status`")
    parser.add_argument("--compare", nargs=2, metavar=("A.csv", "B.csv"), help="compare two finished runs")
    parser.add_argument("--summarize", metavar="RUN.csv", help="rewrite the summary of a finished run")
    parser.add_argument("--self-test", action="store_true", help="run the tests, about 30 seconds")
    args = parser.parse_args(argv)
    if args.interval < 1:
        parser.error("--interval must be at least 1 second")
    if args.minutes <= 0:
        parser.error("--minutes must be more than 0")
    return args


def main(argv: list[str]) -> int:
    args = parse_args(argv)

    if args.self_test:
        os.environ["MEASURE_RESOURCES_LIVE"] = "1"
        test_file = Path(__file__).with_name("test_measure_resources.py")
        return subprocess.run([sys.executable, str(test_file), "-v"]).returncode
    if args.compare:
        print(compare(Path(args.compare[0]), Path(args.compare[1])), end="")
        return 0
    if args.summarize:
        print(write_summary(Path(args.summarize)))
        return 0

    data_dir = Path(args.data_dir or os.environ.get("RECALL_DATA_DIR") or "~/Recall").expanduser()
    target = None if args.baseline else find_target(args)
    csv_path = Path(args.out) if args.out else default_out(args.baseline)
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    meta_path = csv_path.with_suffix(".json")

    print("Reading the conditions at the start...", flush=True)
    start = conditions(target or {}, data_dir, args.note, with_status=not args.no_status)
    start.update({"mode": "baseline" if args.baseline else "app", "interval_s": args.interval,
                  "planned_minutes": args.minutes})
    if args.baseline and start["recall_running"]:
        print("Warning: RecallApp is running, so this is not a clean baseline. "
              "Quit it yourself from its menu for a real baseline.", flush=True)
    meta_path.write_text(json.dumps({"start": start, "end": {}}, indent=2) + "\n")

    what = "the Mac (baseline)" if args.baseline else f"pid {target['pid']} and its children"
    print(f"Sampling {what} every {args.interval:g} s for {args.minutes:g} minutes into {csv_path}. "
          "Ctrl-C stops early and still writes the summary.", flush=True)
    stop_reason = sample_loop(target, data_dir, args.minutes, args.interval, csv_path,
                              start["cpu_cores"] or 1)
    # Ignore a second Ctrl-C while the end conditions and summary are written.
    signal.signal(signal.SIGINT, signal.SIG_IGN)

    print(f"Sampling ended: {stop_reason}. Reading the conditions at the end...", flush=True)
    start["stop_reason"] = stop_reason
    end = conditions(target or {}, data_dir, args.note, with_status=not args.no_status)
    meta_path.write_text(json.dumps({"start": start, "end": end}, indent=2) + "\n")

    print()
    print(write_summary(csv_path))
    print(f"Wrote {csv_path}, {meta_path.name} and {csv_path.with_suffix('.md').name}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
