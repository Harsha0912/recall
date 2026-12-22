from __future__ import annotations

from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import secrets
import select
import shutil
import stat
import subprocess
import sys
import time
import uuid

from . import children, client, guardian
from .core import Hold, Scene, require, stamp, when


APP_ID = "org.example.RecallVisualFixture"
RECALL_ID = "io.github.harsha0912.recall"
VIDEO = re.compile(r"Visual record: recording, steady 1/s trial, (\d+) frames kept, (\d+) segments saved(?:,|$)")
NO_MIC = "Verification only: microphone omitted, system audio requires Call mode"
SILENT = "Audio: system off, 0 clips saved"
PROFILE = '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
          '(deny device-microphone)(deny device-camera)'


def now():
    return datetime.now(timezone.utc)


def say(message):
    print(message, file=sys.stderr, flush=True)


def check_bundle(bundle, revision):
    require(bundle and bundle.is_absolute() and bundle.name == "Recall.app"
            and bundle.parent.name == "app" and "Applications" not in bundle.parts
            and bundle == bundle.resolve() and bundle.is_dir(), "test_bundle_required")
    require(re.fullmatch("[a-f0-9]{40}", revision or ""), "expected_revision_required")
    script = Path(__file__).resolve().parents[1] / "check-verification-app.sh"
    result = subprocess.run(["/bin/bash", script, bundle, revision],
                            capture_output=True, timeout=40)
    require(result.returncode == 0 and result.stdout.strip() == f"Verified lab build {revision}".encode(),
            "verification_build_required")
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == RECALL_ID
            and info.get("CFBundleExecutable") == "RecallApp"
            and not any(key in info for key in ("SUFeedURL", "RecallRevision", "RecallSchemaVersion")),
            "wrong_verification_bundle")
    teams = set()
    for item in [bundle, bundle / "Contents/MacOS/recall"]:
        signature = subprocess.run(
            ["/usr/bin/codesign", "--verify", "--strict",
             f'-R=anchor apple generic and identifier "{RECALL_ID}"', item],
            capture_output=True, timeout=15)
        require(signature.returncode == 0, "verification_signature_required")
        teams.add(client.signing_details(item))
    require(len(teams) == 1, "verification_signature_mismatch")


def verify_console(account, *, admin_test=False):
    uid = os.getuid()
    require(uid >= 501 and os.geteuid() == uid and pwd.getpwuid(uid).pw_name == account,
            "dedicated_account_required")
    require(admin_test or 80 not in os.getgroups(), "dedicated_standard_account_required")
    require(sys.stdin.isatty() and sys.stderr.isatty() and os.stat("/dev/console").st_uid == uid
            and not any(name in os.environ for name in ("SSH_CLIENT", "SSH_TTY", "SSH_CONNECTION",
                                                         "SUDO_USER")), "local_console_required")
    active = subprocess.run(["/usr/bin/pgrep", "-u", str(uid), "-x", "RecallApp"],
                            capture_output=True, timeout=5)
    require(active.returncode == 1 and not active.stderr, "test_account_busy")
    require(shutil.disk_usage("/private/tmp").free >= 10 * 1024**3, "disk_space")


def authorize(*, admin_test=False):
    say("Use only a dedicated test login, with one display and no personal apps or accounts.")
    if admin_test:
        say("This run allows a dedicated admin login. Never grant an elevation request.")
    say("The recorder can see the whole display, including any alerts. Keep other windows closed.")
    say("This records a generated window with audio off, checks images in a local Codex session,")
    say("then revokes the test registration and removes this run’s test data.")
    say("In Welcome, grant Accessibility and Screen Recording only. Close Welcome without starting.")
    say("If macOS quits Recall, run this same check again. macOS permissions persist after the test.")
    say("Then choose Allow Full Access for Codex in Settings → AI Apps on This Mac → Manage, for this test.")
    say("Type TEST here to continue, or press Return to stop.")
    require(input() == "TEST", "operator_cancelled")


def read_json(file):
    fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and st.st_nlink == 1
                and st.st_size <= 131072, "unsafe_test_file")
        document = json.load(stream)
        require(isinstance(document, dict), "invalid_test_state")
        return document


def write_json(file, data):
    staging = file.with_name("." + secrets.token_hex(12))
    with staging.open("x") as stream:
        json.dump(data, stream, separators=(",", ":"))
    staging.replace(file)


def validate_status(status, control, bundle, pid, revision, started, clock):
    require(status.get("pid") == pid and status.get("verificationRevision") == revision
            and status.get("appPath") == str(bundle) and not status.get("revision"),
            "wrong_app_or_revision")
    written = when(status.get("writtenAt"))
    require(written.timestamp() >= started - 1 and -1 <= clock - written.timestamp() <= 45,
            "stale_status")
    require(status.get("state") in ("starting", "paused", "recording", "needs-permission"),
            "recorder_not_ready")
    lines = status.get("sources") or []
    require(isinstance(lines, list) and all(isinstance(s, str) for s in lines)
            and NO_MIC in lines and control.get("callMode") is False,
            "audio_isolation_not_confirmed")
    require(control.get("visualRecordEnabled") is True and
            control.get("visualTrial", {}).get("steadySampling") is True, "sampling_off")
    audio = [line for line in lines if line.startswith("Audio:")]
    require(not audio or audio == [SILENT], "unexpected_audio")
    if status["state"] == "recording":
        require(audio == [SILENT], "audio_isolation_not_confirmed")
        require(status.get("screenRecording") == "granted" and
                status.get("accessibilityTrusted") is True, "missing_screen_permissions")


def sources_paused(status, control, requested):
    if control.get("paused") is not True or control.get("pausedUntil") is not None:
        return False
    if status.get("state") != "paused" or status.get("message"):
        return False
    if when(status.get("writtenAt")).timestamp() < int(requested):
        return False
    for name in ("Screen text", "Visual record"):
        rows = [s for s in status["sources"] if s.startswith(name + ":")]
        if rows != [name + ": paused"]:
            return False
    return True


def permissions_ready(status):
    return status.get("screenRecording") == "granted" and status.get("accessibilityTrusted") is True


def video_progress(status):
    if status["state"] != "recording":
        return None
    lines = [s for s in status["sources"] if s.startswith("Visual record: ")]
    match = VIDEO.match(lines[0]) if len(lines) == 1 else None
    return (int(match[1]), int(match[2])) if match else None


def check_capacity(root):
    require(shutil.disk_usage(root).free >= 10 * 1024**3, "disk_space")
    size = 0
    for base, _, files in os.walk(root, onerror=capacity_error):
        for file in files:
            try:
                size += (Path(base) / file).lstat().st_size
            except FileNotFoundError:
                continue
            require(size < 2 * 1024**3, "test_size_limit")


def capacity_error(error):
    raise Hold("test_size_unknown")


def app_environment(root):
    return dict(client.environment(root), RECALL_VERIFICATION_NO_MIC="1", RECALL_VIDEO_SEGMENT_SECONDS="10")


def initial_control():
    return dict(paused=True, callMode=False, visualRecordEnabled=True,
                visualTrial={"steadySampling": True})


def test_settings():
    return {
        "captureIntervalSeconds": 0.5,
        "recordPrivateWindows": False,
        "hotKeys": {name: "" for name in ["pause", "callMode", "search", "context", "replay", "pin"]},
        "server": {"enabled": False, "port": 3949},
    }


def stop_child(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)


class Desktop:
    def __init__(self, root, bundle, revision, pattern, report, *, admin_test=False):
        self.root = root
        self.report = report
        self.admin_test = admin_test
        self.cleanup = report["cleanup"]
        self.cleanup.update(app="not_started", test_keys="not_used", session="not_started",
                            fixture="not_started", registration="not_created")
        self.capacity_due = 0
        self.session_pid = None
        self.registration_id = None
        self.registration_grant = None
        self.account = pwd.getpwuid(os.getuid()).pw_name
        self.bundle = bundle
        self.revision = revision
        self.pattern = pattern
        self.data = root / "data"
        self.cli = bundle / "Contents/MacOS/recall"
        self.app = None
        self.finished = False
        self.fixture = None
        self.display = None
        self.launch_id = None
        self.config = test_settings()
        self.registration = self.data / "visual-codex.json"
        self.receipt = self.data / "visual-codex-connected.json"
        self.env = app_environment(root)

    def command(self, *args):
        result = subprocess.run(["/usr/bin/sandbox-exec", "-p", PROFILE, self.cli, *args,
                                 "--data-dir", self.data], env=self.env, cwd=self.root / "work",
                                stdin=subprocess.DEVNULL, capture_output=True, timeout=12)
        require(result.returncode == 0, "test_command_failed")

    def status(self, *, check_fixture=True):
        require(self.app.poll() is None, "test_app_exited")
        require(os.stat("/dev/console").st_uid == os.getuid(), "changed_console")
        if check_fixture and self.fixture is not None:
            require(self.fixture.poll() is None, "fixture_lost_focus")
            require(not select.select([self.fixture.stdout], [], [], 0)[0], "fixture_cancelled")
        if time.monotonic() >= self.capacity_due:
            check_capacity(self.root)
            self.capacity_due = time.monotonic() + 1
        status = read_json(self.data / "app-status.json")
        control = read_json(self.data / "control.json")
        validate_status(status, control, self.bundle, self.app.pid, self.revision, self.started, time.time())
        require(read_json(self.data / "config.json") == self.config, "test_settings_changed")
        current = status.get("launchID")
        require(current and (not self.launch_id or current == self.launch_id), "test_app_replaced")
        require(str(uuid.UUID(current)).upper() == current, "invalid_launch_id")
        self.launch_id = current
        return status

    def wait(self, condition, seconds, code):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(0.1)
        raise Hold(code)

    def paused(self):
        status = self.status()
        require(status["state"] != "recording", "early_recording")
        return status["state"] == "paused" and not status.get("message")

    def register(self):
        old_id = self.registration_id
        require(not self.registration.exists() and not self.receipt.exists(), "existing_registration")
        client.invoke(self.root, [self.cli, "connect", "--client", "codex", "--visual",
                                  "--data-dir", self.data], self.bundle)
        self.cleanup["registration"] = "unconfirmed"
        record = read_json(self.registration)
        require(record.get("kind") == "codex" and record.get("fullAccess") is None,
                "unexpected_existing_grant")
        self.registration_id = str(uuid.UUID(record["id"])).upper()
        require(old_id != self.registration_id, "reused_registration")

    def remove_registration(self):
        require(read_json(self.registration).get("id") == self.registration_id, "changed_registration")
        client.invoke(self.root, [self.cli, "connect", "--client", "codex", "--visual",
                                  "--revoke", "--data-dir", self.data], self.bundle)
        require(not self.registration.exists() and not self.receipt.exists(), "registration_still_present")
        listed = client.invoke(self.root, [self.root / "bin/codex", "mcp", "list", "--json"])
        require(json.loads(listed) == [], "client_config_not_removed")
        self.cleanup["registration"] = "removed"

    def connected(self):
        if not self.receipt.exists():
            return False
        require(read_json(self.receipt).get("id") == self.registration_id, "wrong_registration")
        files = list((self.data / "sessions").glob("*.session"))
        require(len(files) == 1, "unexpected_session_count")
        record = read_json(files[0])
        require(record.get("kind") == "mcp-visual" and record.get("id") == files[0].stem
                and not children.exited(record.get("pid")), "missing_relay")
        require(self.session_pid in (None, record["pid"]), "changed_relay")
        self.session_pid = record["pid"]
        self.cleanup["session"] = "unconfirmed"
        return True

    def drained(self):
        files = (self.data / "sessions").glob("*.session")
        return not any(files) and (self.session_pid is None or children.exited(self.session_pid))

    def wait_for_drain(self):
        self.wait(self.drained, 8, "undrained_relay")
        self.session_pid = None
        self.cleanup["session"] = "drained"

    def setup_ready(self):
        if self.app.poll() is not None:
            raise Hold("relaunch_after_permissions")
        paused = self.paused()
        require(read_json(self.data / "control.json").get("paused") is True, "early_recording")
        return paused and permissions_ready(self.status()) and (self.data / "onboarding.json").is_file()

    def start(self):
        require(not any(self.data.iterdir()), "test_folder_not_empty")
        write_json(self.data / "config.json", self.config)
        write_json(self.data / "control.json", initial_control())
        write_json(self.data / "screen-images.json", dict(version=1, enabled=True))
        self.register()
        self.cleanup_tool = self.root / "Cleanup"
        result = subprocess.run(["/usr/bin/xcrun", "swiftc", "-swift-version", "6", "-j", "6",
                                 Path(__file__).with_name("Cleanup.swift"), "-o", self.cleanup_tool],
                                capture_output=True, timeout=90)
        require(result.returncode == 0, "cleanup_tool_unavailable")
        verify_console(self.account, admin_test=self.admin_test)
        check_bundle(self.bundle, self.revision)
        self.started = time.time()
        self.cleanup.update(app="unconfirmed", test_keys="unconfirmed")
        self.app = guardian.GuardedApp(self.root, self.bundle, self.revision, self.env)
        say("Keep Recall paused. Grant missing screen permissions in Welcome, then close it.")
        say("If macOS quits the app, rerun this command with the same signed copy.")
        self.wait(lambda: (self.data / "app-status.json").exists() or self.app.poll() is not None,
                  45, "test_start_timeout")
        self.wait(self.setup_ready, 240, "finish_permissions_while_paused")
        self.wait(lambda: (self.data / "relay/mcp.sock").is_socket(), 10, "relay_not_ready")
        say("In the test Recall, open Settings → AI Apps on This Mac → Manage Codex and Claude Desktop…")
        say("Check the Codex row and choose Allow Full Access for this disposable test.")
        say("Leave this Mac untouched while the patterns are visible. Escape cancels the test.")

    def authorized(self):
        if not self.setup_ready() or not self.connected():
            return False
        saved = read_json(self.registration)
        require(saved.get("id") == self.registration_id, "changed_registration")
        grant = saved.get("fullAccess")
        if not grant:
            return False
        require(grant["identifier"] == "codex" and grant["team"] == client.CODEX_TEAM
                and self.registration_grant in (None, grant),
                "wrong_test_client")
        self.registration_grant = grant
        return True

    def show(self, token):
        if not self.fixture:
            app = self.root / "Fixture.app/Contents"
            (app / "MacOS").mkdir(parents=True)
            binary = app / "MacOS/Pattern"
            shutil.copy2(self.pattern, binary)
            (app / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleExecutable": "Pattern", "CFBundleIdentifier": APP_ID,
                "CFBundleName": "Visual Fixture", "CFBundlePackageType": "APPL",
                "CFBundleVersion": "1", "NSHighResolutionCapable": True,
            }))
            self.fixture = subprocess.Popen(
                ["/usr/bin/sandbox-exec", "-p", PROFILE, binary, "show"],
                env={**self.env, "RECALL_VISUAL_FIXTURE": "1"}, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0, start_new_session=True)
            self.cleanup["fixture"] = "unconfirmed"
        self.fixture.stdin.write(f"show {token}\n".encode())
        self.fixture.stdin.flush()
        channel = self.fixture.stdout
        require(select.select([channel], [], [], 10)[0], "fixture_not_frontmost")
        ready = re.fullmatch(rb"READY ([1-9][0-9]{0,9})\n", channel.readline(24))
        require(ready is not None, "fixture_not_frontmost")
        display = int(ready[1])
        require(display <= 0xffffffff and self.display in (None, display), "changed_display")
        self.display = display

    def recording_ready(self):
        progress = video_progress(self.status())
        return bool(progress and progress[0] > 0)

    def saved(self):
        status = self.status()
        require(status["state"] == "recording", "capture_interrupted")
        progress = video_progress(status)
        require(progress is not None, "screen_not_recording")
        require(read_json(self.registration).get("fullAccess") == self.registration_grant,
                "grant_disappeared")
        return progress[1]

    def hold(self, seconds):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            self.saved()
            time.sleep(0.1)

    def pause(self):
        requested = time.time()
        self.command("pause")
        self.wait(lambda: sources_paused(self.status(check_fixture=False),
                                         read_json(self.data / "control.json"), requested),
                  20, "pause_unconfirmed")
        self.app.send(b"P")

    def capture(self):
        self.wait(self.authorized, 120, "grant_not_confirmed")
        first, middle, last = (secrets.token_hex(8) for _ in range(3))
        self.show(first)
        require(self.authorized() and self.fixture.poll() is None, "grant_disappeared")
        self.report["live_capture"] = "requested"
        self.app.send(b"R")
        try:
            self.command("resume")
            self.wait(self.recording_ready, 30, "waiting_for_video")
            self.report["live_capture"] = "recording"
            self.hold(4)
            since = stamp(now())
            self.hold(6)
            self.show(middle)
            self.middle_at = now()
            self.hold(8)
            self.show(last)
            self.last_at = now()
            self.hold(6)
            until = stamp(now())
            before = self.saved()
            self.wait(lambda: self.saved() >= before + 2, 40, "video_not_saved")
        finally:
            self.pause()
            self.report["live_capture"] = "paused"
        self.status()
        self.stop_fixture()
        self.scene = Scene(first, middle, last, since, until)
        return self.scene

    def interval_seen(self, times, first_hash):
        first, middle, last = map(when, times)
        self.replay = {"at": times[-1]}
        require(first < self.middle_at <= middle < self.last_at <= last, "wrong_frame_time")

    def hide(self, enabled):
        require(self.authorized(), "grant_disappeared")
        self.config["claudeHiddenBundleIDs"] = [APP_ID] if enabled else []
        write_json(self.data / "config.json", self.config)

    def revoke(self):
        require(self.authorized(), "grant_disappeared")
        self.remove_registration()

    def confirm_revoked(self, reply):
        reply.revoked()
        self.wait_for_drain()
        require(self.paused() and not self.registration.exists() and not self.receipt.exists()
                and (self.data / "relay/mcp.sock").is_socket(), "inconclusive_revocation")
        return "revoked_session_closed"

    def control(self):
        require(self.connected() and self.paused(), "control_not_connected")
        reply = yield self.replay
        reply.awaiting_review()
        require(self.connected() and self.paused() and
                read_json(self.registration).get("fullAccess") is None, "control_failed")

    def check_fresh_session(self):
        say("The final control should show a preview. Leave it unanswered for about 20 seconds.")
        self.register()
        client.drive(self.root, self.control(), self.cleanup, self.bundle, label="control_codex")
        self.wait_for_drain()
        self.remove_registration()
        self.report["counts"]["individual_review_restored"] = 1
        self.finished = True

    def clear_test_keys(self):
        if self.app is None:
            return
        require(self.app.poll() is not None and children.exited(self.app.pid),
                "test_app_not_stopped")
        result = subprocess.run([self.cleanup_tool, self.root.name], env=self.env,
                                cwd=self.root, capture_output=True, timeout=15)
        require(result.returncode == 0, "isolated_key_cleanup_failed")
        self.cleanup["test_keys"] = "removed_or_absent"

    def stop_app(self):
        if not self.app:
            return
        if self.app.poll() is not None:
            self.app.close()
            if not children.exited(self.app.pid):
                try:
                    self.command("pause")
                finally:
                    self.command("quit", "--app-pid", str(self.app.pid))
                self.wait(lambda: children.exited(self.app.pid), 20, "test_app_not_stopped")
            self.cleanup["app"] = "unexpected_exit"
            require(not self.finished, "test_app_exited")
            return
        try:
            try:
                self.command("pause")
            finally:
                self.command("quit", "--app-pid", str(self.app.pid))
                require(self.app.wait(timeout=20) == 0, "test_app_failed")
        finally:
            self.app.close()
            require(children.exited(self.app.pid), "test_app_not_stopped")
            self.cleanup["app"] = "exited" if self.app.returncode == 0 else "failed"

    def stop_fixture(self):
        if not self.fixture:
            return
        fixture, self.fixture = self.fixture, None
        try:
            try:
                if self.cleanup["app"] != "unconfirmed" or self.report.get("live_capture") == "paused":
                    fixture.stdin.write(b"quit\n")
                fixture.stdin.close()
            except BrokenPipeError:
                fixture.stdin.close()
            require(fixture.wait(timeout=48 if self.cleanup["app"] == "unconfirmed" else 3) == 0,
                    "fixture_failed")
        finally:
            if fixture.poll() is None:
                stop_child(fixture)
                self.cleanup["fixture"] = "forced"
            else:
                self.cleanup["fixture"] = "exited" if fixture.returncode == 0 else "failed"
            fixture.stdout.close()

    def stop(self):
        failures = []
        actions = [self.stop_app, self.stop_fixture]
        if self.registration_id and self.registration.exists():
            actions.append(self.remove_registration)
        if self.cleanup["session"] != "not_started" or (self.data / "sessions").is_dir():
            actions.append(self.wait_for_drain)
        actions.append(self.clear_test_keys)
        for action in actions:
            try:
                action()
            except (Hold, OSError, ValueError, subprocess.SubprocessError, KeyboardInterrupt) as error:
                failures.append(error)
        if failures:
            raise Hold("cleanup_incomplete") from None


@contextmanager
def supervised(root, bundle, revision, pattern, report, *, admin_test=False):
    lab = Desktop(root, bundle, revision, pattern, report, admin_test=admin_test)
    try:
        lab.start()
        yield lab
    finally:
        lab.stop()
