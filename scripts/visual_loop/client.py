from __future__ import annotations

import http.server
import json
import os
import plistlib
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import time

from . import children
from .core import Hold, Reply, require


TOOL = "get_screen_image"
SERVER = "recall-visual"
MAX_BODY = 24 * 1024 * 1024


CODEX_TEAM = "2DC432GLL2"


def signing_details(path):
    info = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=2", path],
                          capture_output=True, timeout=15)
    team = re.search(rb"(?m)^TeamIdentifier=([A-Z0-9]{10})$", info.stderr)
    require(info.returncode == 0 and team and re.search(rb"flags=0x[0-9a-f]+\([^)]*\bruntime\b", info.stderr),
            "hardened_signature_required")
    entitlements = subprocess.run(["/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", path],
                                  capture_output=True, timeout=15)
    require(entitlements.returncode == 0, "unreadable_signature")
    try:
        grants = plistlib.loads(entitlements.stdout) if entitlements.stdout else {}
    except (ValueError, plistlib.InvalidFileException):
        raise Hold("unreadable_signature") from None
    require(isinstance(grants, dict) and not any(grants.get(k) for k in (
        "com.apple.security.get-task-allow", "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.disable-library-validation")), "ineligible_signature")
    return team[1].decode()


def signed_client(path):
    path = Path(path).resolve()
    signature = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict",
         '-R=anchor apple generic and identifier "codex"',
         path], capture_output=True, timeout=15
    )
    require(signature.returncode == 0, "native_codex_signature")
    require(signing_details(path) == CODEX_TEAM, "native_codex_team")
    return path


def locate_codex(specified):
    if specified:
        return signed_client(specified)
    choices = []
    command = shutil.which("codex")
    if command:
        executable = Path(command).resolve()
        choices.append(executable)
        if executable.name == "codex.js":
            choices.extend(sorted(executable.parents[1].glob(
                "node_modules/@openai/codex-darwin-*/vendor/*/bin/codex"
            )))
    choices.append(Path("/Applications/Codex.app/Contents/Resources/codex"))
    for choice in choices:
        if choice.is_file() and choice.name == "codex":
            return signed_client(choice)
    raise Hold("native_codex_missing")


def profile(root, port=None, bundle=None):
    def subpath(folder):
        raw = str(folder)
        require(re.fullmatch(r"/[a-zA-Z0-9_./ -]+", raw) and Path(folder).resolve() == folder,
                "unsafe_sandbox_path")
        return '(subpath "' + raw + '")'

    work = subpath(root)
    app = "(allow file-read* " + subpath(bundle) + ")" if bundle else ""
    local = f'(allow network-outbound (remote tcp "localhost:{port}"))' if port else ""
    return f"""(version 1)
(allow default)
(deny network*)
(allow network-outbound (remote unix-socket {work}))
(allow network-bind network-inbound (local unix-socket {work}))
{local}
(deny file-write*)
(deny file-read* (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp")
    (subpath "/private/var/folders") (subpath "/Library/Keychains"))
(allow file-read-metadata (literal "/private/tmp"))
(allow file-read* file-write* {work})
{app}
(allow file-write* (literal "/dev/null") (literal "/dev/dtracehelper"))
(deny mach-lookup (global-name "com.apple.tccd") (global-name "com.apple.tccd.system")
    (global-name "com.apple.securityd.xpc") (global-name "com.apple.secd")
    (global-name "com.apple.security.agent") (global-name "com.apple.appleeventsd")
    (global-name "com.apple.replayd") (global-name "com.apple.pasteboard.1")
    (global-name "com.apple.audio.coreaudiod") (global-name "com.apple.windowserver.active"))
(deny device-microphone)
(deny device-camera)
(deny appleevent-send)
"""


def environment(root):
    return {
        "HOME": str(root / "home"), "CFFIXED_USER_HOME": str(root / "home"),
        "TMPDIR": str(root / "tmp") + "/", "CODEX_HOME": str(root / "client"),
        "XDG_CACHE_HOME": str(root / "home/cache"), "XDG_CONFIG_HOME": str(root / "home/config"),
        "PATH": str(root / "bin") + ":/usr/bin:/bin:/usr/sbin:/sbin",
        "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0",
        "TERM": "dumb", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TZ": "UTC",
        "RECALL_DATA_DIR": str(root / "data"), "RECALL_MODELS_DIR": str(root / "models"),
        "RECALL_KEYCHAIN_SERVICE": "org.example.recall.visual-test." + root.name,
        "RECALL_TEST_HOOKS": "1", "RUST_LOG": "error"
    }


def prepare(root, source):
    for item in ("home", "client", "bin", "work", "tmp", "data", "models"):
        (root / item).mkdir(mode=0o700)
    exe = root / "bin/codex"
    shutil.copyfile(source, exe)
    exe.chmod(0o700)
    signed_client(exe)
    check = invoke(root, [exe, "mcp", "list", "--json"])
    require(json.loads(check) == [], "nonempty_codex_profile")
    return exe


def invoke(root, args, bundle=None):
    result = subprocess.run(
        ["/usr/bin/sandbox-exec", "-p", profile(root, bundle=bundle), *args],
        cwd=root / "work", env=environment(root), capture_output=True, stdin=subprocess.DEVNULL,
        timeout=30,
    )
    require(result.returncode == 0, "isolated_setup_failed")
    return result.stdout


def tool(payload):
    found = []
    for item in payload.get("tools", []):
        name = item.get("name", "")
        if item.get("type") == "namespace":
            for child in item.get("tools", []):
                if child.get("name") == TOOL:
                    found.append((name, TOOL))
        elif name in (f"mcp__{SERVER}__{TOOL}", f"mcp__recall_visual__{TOOL}"):
            found.append((None, name))
    require(len(found) == 1, "image_tool_missing")
    namespace, name = found[0]
    require(not namespace or namespace in ("mcp__recall-visual", "mcp__recall_visual"),
            "wrong_mcp_server")
    return name, namespace


def events(item, model):
    meta = dict(id="resp_" + secrets.token_hex(8), object="response", model=model,
                created_at=int(time.time()), status="in_progress", output=[])
    packets = [
        ("response.created", dict(response=meta)),
        ("response.output_item.done", dict(output_index=0, item=item)),
        ("response.completed", dict(response={**meta, "status": "completed", "output": [item],
            "usage": dict(input_tokens=1, output_tokens=1, total_tokens=2)})),
    ]
    return "".join("event: " + name + "\ndata: " +
                   json.dumps(dict(type=name, sequence_number=i + 1, **fields)) + "\n\n"
                   for i, (name, fields) in enumerate(packets)).encode()


class LocalResponses(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_POST(self):
        server = self.server
        try:
            require(self.path == server.route + "/responses", "unexpected_route")
            require("Authorization" not in self.headers and "Cookie" not in self.headers,
                    "unexpected_credentials")
            size = int(self.headers.get("Content-Length", "0"))
            require(0 < size <= MAX_BODY and "Transfer-Encoding" not in self.headers, "request_size")
            raw = self.rfile.read(size)
            require(len(raw) == size, "truncated_response")
            payload = json.loads(raw)
            require(isinstance(payload, dict), "invalid_local_response")
            try:
                if server.call is None:
                    server.name, server.namespace = tool(payload)
                    args = next(server.steps)
                else:
                    reply = Reply.parse(payload, server.call)
                    args = server.steps.send(reply)
                server.call = "call_" + secrets.token_hex(12)
                item = dict(type="function_call", id="fc_" + secrets.token_hex(8),
                            name=server.name, arguments=json.dumps(args),
                            call_id=server.call, status="completed")
                if server.namespace:
                    item["namespace"] = server.namespace
            except StopIteration:
                server.done = True
                item = dict(type="message", id="msg_" + secrets.token_hex(8), role="assistant",
                            status="completed", content=[dict(type="output_text",
                                text="Local verification completed.", annotations=[])])
            data = events(item, payload["model"])
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Connection", "close")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            self.wfile.flush()
        except Hold as failure:
            server.failure = failure
        except (ValueError, KeyError, TypeError, OSError, AttributeError):
            server.failure = Hold("invalid_local_response")
        finally:
            self.close_connection = True


class Endpoint(http.server.HTTPServer):
    def get_request(self):
        conn, address = super().get_request()
        conn.settimeout(10)
        return conn, address

    def handle_error(self, request, client_address):
        self.failure = Hold("local_transport_failed")


def drive(root, steps, cleanup, bundle=None, label="codex"):
    with Endpoint(("127.0.0.1", 0), LocalResponses) as server:
        server.timeout = 0.3
        server.route = "/" + secrets.token_hex(18) + "/v1"
        port = server.server_port
        server.steps, server.call, server.done, server.failure = steps, None, False, None
        config = {
            "model_provider": "local_test", "model": "gpt-6.3-astra",
            "model_providers.local_test.name": "Local verification",
            "model_providers.local_test.wire_api": "responses",
            "model_providers.local_test.base_url": f"http://127.0.0.1:{port}{server.route}",
            "model_providers.local_test.requires_openai_auth": False,
            "model_providers.local_test.request_max_retries": 0,
            "model_providers.local_test.stream_max_retries": 0,
            "model_providers.local_test.supports_websockets": False,
            "model_providers.local_test.stream_idle_timeout_ms": 270000,
            "analytics.enabled": False, "feedback.enabled": False, "web_search": "disabled",
            "mcp_servers.recall-visual.startup_timeout_sec": 25,
            "mcp_servers.recall-visual.tool_timeout_sec": 30,
            "mcp_servers.recall-visual.required": True,
            "mcp_servers.recall-visual.tools.get_screen_image.approval_mode": "approve",
        }
        args = ["/usr/bin/sandbox-exec", "-p", profile(root, port, bundle), root / "bin/codex",
                "exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--json"]
        for key, value in config.items():
            args.extend(["-c", f"{key}={json.dumps(value)}"])
        args.append("Run the local generated screen test.")
        with children.group(cleanup, label, args, cwd=root / "work", env=environment(root),
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL) as process:
            try:
                deadline = time.monotonic() + (330 if bundle else 90)
                while not server.done:
                    require(time.monotonic() < deadline, "codex_timeout")
                    require(process.poll() is None, "client_exited")
                    server.handle_request()
                    if server.failure:
                        raise server.failure
                require(process.wait(timeout=15) == 0, "client_exit_failure")
                require(not (root / "client/auth.json").exists(), "unexpected_credentials")
            finally:
                steps.close()
