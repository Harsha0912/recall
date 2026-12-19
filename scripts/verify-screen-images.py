#!/usr/bin/env python3
from __future__ import annotations

import argparse
from contextlib import contextmanager
import json
import hashlib
import os
from pathlib import Path
import secrets
import re
import shutil
import signal
import subprocess
import sys
import time

SCRIPTS = Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))

from visual_loop import children, client, desktop, fixture
from visual_loop.core import Hold, require, scenario


def git(*args):
    return subprocess.check_output(["/usr/bin/git", "--no-optional-locks", *args], cwd=ROOT,
                                   stderr=subprocess.DEVNULL, timeout=18, env={
                                       "HOME": "/var/empty", "GIT_CONFIG_NOSYSTEM": "1",
                                       "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                                       "GIT_CONFIG_GLOBAL": "/dev/null",
                                       "GIT_TERMINAL_PROMPT": "0",
                                   }).decode().strip()


def stamp_source():
    revision = git("rev-parse", "HEAD")
    require(re.fullmatch(r"[a-f0-9]{40}", revision), "unverified_source")
    return revision, bool(git("status", "--porcelain", "--untracked-files=all"))


def has_dependencies():
    build = ROOT / ".build"
    return (not build.is_symlink() and (build / "checkouts").is_dir()
            and (build / "artifacts").is_dir() and (build / "workspace-state.json").is_file())


def digest_file(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        while block := stream.read(1024 * 1024):
            result.update(block)
    return result.hexdigest()


@contextmanager
def workspace(report):
    root = Path("/private/tmp") / ("recall-loop-" + secrets.token_hex(8))
    require(root.parent.is_dir() and root.resolve() == root, "mac_scratch_unavailable")
    root.mkdir(mode=0o700)
    identity = root.stat()
    try:
        yield root
    finally:
        cleanup = report["cleanup"]
        cleanup["workspace"] = "unconfirmed"
        if cleanup.get("app") == "unconfirmed":
            cleanup["workspace"] = "held_until_exit"
            raise Hold("test_app_not_stopped")
        require(root.is_dir() and not root.is_symlink() and os.path.samestat(root.stat(), identity),
                "workspace_changed")
        shutil.rmtree(root)
        require(not root.exists(), "cleanup_failed")
        cleanup["workspace"] = "removed"


def build_pattern(root):
    path = root / "Pattern"
    result = subprocess.run([
        "/usr/bin/xcrun", "swiftc", "-swift-version", "6", "-j", "6", "-parse-as-library",
        SCRIPTS / "visual_loop/Pattern.swift", "-o", path,
    ], cwd=ROOT, env=compiler_environment(root),
       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
    require(result.returncode == 0, "pattern_compile")
    require(subprocess.run([path, "check"], capture_output=True, timeout=10).returncode == 0,
            "pattern_controls")
    return path


def compiler_environment(root):
    return {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(root / "home"),
            "CFFIXED_USER_HOME": str(root / "home"), "TMPDIR": str(root / "tmp") + "/",
            "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/false",
            "SWIFTPM_MAXIMUM_CONCURRENT_OPERATIONS": "6"}


def build_environment(root):
    env = client.environment(root)
    env.pop("CODEX_HOME")
    env.update(compiler_environment(root), RECALL_GENERATED_IMAGE_LOOP=str(root / "exchange"))
    return env


def swift_profile(root):
    def path(directory):
        return f'(subpath {json.dumps(str(directory.resolve()), ensure_ascii=False)})'
    ancestors = "".join(f'(literal {json.dumps(str(parent), ensure_ascii=False)})'
                        for parent in ROOT.parents if parent != Path("/"))
    writable = [root, ROOT / ".build"]
    for name in ["DARWIN_USER_TEMP_DIR", "DARWIN_USER_CACHE_DIR"]:
        target = Path(subprocess.check_output(["/usr/bin/getconf", name], text=True).strip())
        require(str(target.resolve()).startswith("/private/var/folders/"), "unsafe_compiler_cache")
        writable.append(target)
    return ('(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
            "(deny device-camera)(deny device-microphone)(deny appleevent-send)"
            f'(deny file-write*)(allow file-write* (literal "/dev/null"){"".join(map(path, writable))})'
            f'(deny file-read* (subpath "/Users"))(allow file-read-metadata {ancestors})'
            f'(allow file-read* {path(ROOT)})')


def generated(root, lab, report):
    cleanup = report["cleanup"]
    counts = report["counts"]
    require(has_dependencies(), "prepare_dependencies")
    cleanup["synthetic_library"] = "unconfirmed"
    env = build_environment(root)
    args = ["/usr/bin/sandbox-exec", "-p", swift_profile(root),
            "/usr/bin/swift", "test", "-j", "6", "--disable-index-store", "--disable-sandbox",
            "--skip-update", "--force-resolved-versions", "--no-parallel",
            "--filter", "exerciseGeneratedImageLoop"]
    with (root / "swift.txt").open("xb") as out, children.group(
            cleanup, "swift", args, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
            env=env) as process:
        try:
            deadline = time.monotonic() + 1800
            while not (lab.folder / "ready.json").exists():
                require(process.poll() is None, "generated_server_not_ready")
                require(time.monotonic() < deadline, "generated_server_timeout")
                time.sleep(0.1)
            client.drive(root, scenario(lab, counts), cleanup)
            lab.drained(cleanup)
            deadline = time.monotonic() + 10
            while not (lab.folder / "control.json").exists():
                require(process.poll() is None and time.monotonic() < deadline, "control_failed")
                time.sleep(0.05)
            client.drive(root, lab.control(counts), cleanup, label="control_codex")
            lab.drained(cleanup, control=True)
            exit_code = process.wait(timeout=35)
            require((root / "swift.txt").stat().st_size <= 32 * 1024 * 1024, "compiler_output_limit")
            output = (root / "swift.txt").read_bytes()
            check_swift(output)
            require(exit_code == 0, "swift_process_failed")
            counts["verified_video_samples"] = 22
            counts["registration_refused"] = 1
            counts["new_session"] = 1
            cleanup["synthetic_library"] = "removed"
        finally:
            if process.poll() is None:
                (lab.folder / "abort").touch()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.terminate()


def check_swift(output):
    for message in (b"Plaintext playback remained", b"Fixture cleanup failed", b"Inspection cleanup failed"):
        require(message not in output, "generated_cleanup_failed")
    passed = re.findall(rb"Test ([a-zA-Z0-9_]+)\([^\n)]*\) passed after ", output)
    require(passed == [b"exerciseGeneratedImageLoop"]
            and not re.search(rb"exerciseGeneratedImageLoop\(\) (?:skipped|failed|recorded)", output),
            "missing_test_result")


def interrupt(signum, frame):
    raise KeyboardInterrupt


def options():
    for signum in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(signum, interrupt)
    parser = argparse.ArgumentParser(description="Check recorded image delivery to a local Codex request.")
    parser.add_argument("mode", choices=["doctor", "transport", "generated", "desktop"])
    parser.add_argument("--app", type=Path, help="Stable test bundle under app/Recall.app")
    parser.add_argument("--revision", help="Independently reviewed 40-character source revision")
    parser.add_argument("--test-account", help="Dedicated macOS user for desktop checks")
    parser.add_argument("--allow-admin-test-account", action="store_true",
                        help="Permit the named, dedicated lab login to belong to the admin group. Never elevate.")
    parser.add_argument("--codex", type=Path, help="Native signed Codex binary")
    parser.add_argument("--repeat", type=int, choices=range(1, 11), default=1,
                        help="Fresh generated or transport runs. Stop at the first failed check.")
    args = parser.parse_args()
    if args.allow_admin_test_account and not args.test_account:
        parser.error("Name the dedicated test login first.")
    if args.mode in ("doctor", "desktop") and args.repeat != 1:
        parser.error("Attended checks run one at a time.")
    if args.mode in ("generated", "transport") and (args.app or args.test_account):
        parser.error("Headless checks never use the app or a test account.")
    return args


def check(args):
    counts = {}
    report = dict(mode=args.mode, status="hold", cleanup={"workspace": "not_started"}, counts=counts,
                  live_capture="not_started", remote_model=False,
                  attestation={"desktop": "pending", "generated": "simulated",
                               "transport": "fixture", "doctor": "not_tested"}[args.mode])
    stage = "checkout"
    try:
        require(sys.platform == "darwin" and Path("/usr/bin/sandbox-exec").is_file(), "mac_required")
        source = stamp_source()
        report.update(revision=source[0], dirty=source[1], dependencies_prepared=has_dependencies())
        if args.revision is not None:
            require(args.revision == source[0] and not source[1], "unreviewed_source")
        stage = "native_client"
        binary = client.locate_codex(args.codex)
        report["codex_sha256"] = digest_file(binary)
        if args.mode == "desktop" or (args.mode == "doctor" and (args.app or args.test_account)):
            stage = "attended_preflight"
            desktop.check_bundle(args.app, args.revision)
            desktop.verify_console(args.test_account, admin_test=args.allow_admin_test_account)
            report["desktop_preflight"] = "eligible"
        if args.mode == "desktop":
            desktop.authorize(admin_test=args.allow_admin_test_account)
        with workspace(report) as root:
            stage = "isolated_profile"
            report["cleanup"]["workspace"] = "pending"
            copy = client.prepare(root, binary)
            require(digest_file(copy) == report["codex_sha256"], "changed_client")
            report["codex_signature"] = "verified"
            stage = "pattern_controls"
            pattern = build_pattern(root)
            if args.mode == "desktop":
                stage = "supervised_desktop"
                desktop.verify_console(args.test_account, admin_test=args.allow_admin_test_account)
                desktop.check_bundle(args.app, args.revision)
                with desktop.supervised(root, args.app, args.revision, pattern, report,
                                        admin_test=args.allow_admin_test_account) as lab:
                    client.drive(root, scenario(lab, counts), report["cleanup"], args.app)
                    stage = "fresh_registration"
                    lab.check_fresh_session()
                    counts["new_session"] = 1
                    report["attestation"] = "signed_relay"
                    stage = "supervised_shutdown"
            elif args.mode != "doctor":
                stage = "configure_fixture"
                lab = fixture.Generated(root, pattern, linked=args.mode == "generated")
                if args.mode == "generated":
                    stage = "generated_video"
                    generated(root, lab, report)
                else:
                    stage = "client_transport"
                    client.drive(root, scenario(lab, counts), report["cleanup"])
                    lab.drained(report["cleanup"])
            stage = "remove_workspace"
        stage = "source_check"
        require(stamp_source() == source, "source_changed")
        report["status"] = "pass"
    except Hold as error:
        report["reason"] = str(error)
    except KeyboardInterrupt:
        report["reason"] = "cancelled"
    except subprocess.TimeoutExpired:
        report["reason"] = "timed_out"
    except (OSError, ValueError, KeyError, TypeError, AttributeError, EOFError, subprocess.SubprocessError):
        report["reason"] = "unavailable"
    if report["status"] != "pass":
        report["stage"] = stage
    return report


def main():
    args = options()
    os.umask(0o077)
    for index in range(1, args.repeat + 1):
        report = check(args)
        report.update(run=index, planned=args.repeat)
        print(json.dumps(report, sort_keys=True), flush=True)
        if report["status"] != "pass":
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
