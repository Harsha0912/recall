import json
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
from uuid import UUID, uuid4


PROTOCOL = "2025-11-25"
TOOLS = {
    "get_current_context", "search", "ask", "get_timeline", "get_transcript",
    "get_digest", "get_web_searches", "get_recent_activity", "get_recent_errors",
    "get_open_threads",
}


def request(server, method, params):
    message = {"jsonrpc": "2.0", "id": method, "method": method, "params": params}
    server.stdin.write(json.dumps(message) + "\n")
    server.stdin.flush()
    reply = json.loads(server.stdout.readline())
    if reply["jsonrpc"] != "2.0" or reply["id"] != method or "error" in reply:
        sys.exit(f"Invalid MCP response to {method}")
    return reply["result"]


def check(server, data, client):
    info = request(server, "initialize", {
        "protocolVersion": PROTOCOL, "capabilities": {},
        "clientInfo": {"name": client, "version": "1"},
    })
    if info["protocolVersion"] != PROTOCOL or info["serverInfo"]["name"] != "recall":
        sys.exit("Unexpected MCP server or protocol")
    if not isinstance(info["capabilities"]["tools"], dict):
        sys.exit("Missing MCP tools capability")
    server.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
    tools = request(server, "tools/list", {})["tools"]
    if {tool["name"] for tool in tools} != TOOLS or len(tools) != len(TOOLS):
        sys.exit("Unexpected Recall tools")
    if any("image" in tool["name"] for tool in tools):
        sys.exit("A plain MCP connection listed an image tool")
    prompts = request(server, "prompts/list", {})["prompts"]
    if "standup" not in {prompt["name"] for prompt in prompts}:
        sys.exit("Missing Recall standup prompt")
    if "recall-context" not in {prompt["name"] for prompt in prompts}:
        sys.exit("Missing Recall feedback prompt")
    draft = request(server, "prompts/get", {"name": "recall-context", "arguments": {}})
    guidance, = draft["messages"]
    if guidance["role"] != "user" or "get_transcript" not in guidance["content"]["text"]:
        sys.exit("Invalid Recall feedback prompt")
    result = request(server, "tools/call", {"name": "get_current_context", "arguments": {}})
    item, = result["content"]
    if (result["isError"] is not True or item["type"] != "text"
            or not item["text"].startswith(f'Recall had not recorded anything in "{data}"')):
        sys.exit("Expected an empty history in the temporary data folder")
    answer = request(server, "tools/call", {"name": "ask", "arguments": {"q": "What did I see?"}})
    item, = answer["content"]
    if answer["isError"] is not True or item["text"] != result["content"][0]["text"]:
        sys.exit("Expected ask to report the same empty history")
    sessions = data / "sessions"
    if sessions.is_symlink() or not sessions.is_dir() or sessions.stat().st_mode & 0o077:
        sys.exit("Expected a private session directory")
    records = list(sessions.iterdir())
    if len(records) != 1 or records[0].suffix != ".session" or records[0].is_symlink():
        sys.exit("Expected one session record")
    record = records[0]
    if not record.is_file() or record.stat().st_mode & 0o077:
        sys.exit("Expected a private session file")
    lease = json.loads(record.read_text())
    if lease["pid"] != server.pid or lease["kind"] != "mcp" or UUID(lease["id"]) != UUID(record.stem):
        sys.exit("The session record belongs to a different process")
    server.stdin.close()
    if server.stdout.read() or server.wait() != 0:
        sys.exit("Unexpected MCP output or exit status")


def timeout(signum, frame):
    sys.exit("MCP smoke test timed out")


def run(executable, use_flag, registration=None):
    with tempfile.TemporaryDirectory() as home:
        data = Path(home) / "empty history"
        fallback = Path(home) / "unused"
        data.mkdir(mode=0o700)
        fallback.mkdir(mode=0o700)
        command = [executable, "mcp"]
        if use_flag:
            command += ["--data-dir", data]
        client = "recall-smoke"
        expected = {"claude-status.json", "sessions"}
        if registration:
            app, client, current = registration
            owner = data / f"mcp-{app}.json"
            active = uuid4()
            owner.write_text(json.dumps(str(active)))
            expected.add(owner.name)
            command += ["--registration", str(active if current else uuid4())]
        env = {
            "HOME": home, "CFFIXED_USER_HOME": home, "TMPDIR": home,
            "RECALL_DATA_DIR": str(fallback if use_flag else data),
            "RECALL_KEYCHAIN_SERVICE": "recall-smoke-" + Path(home).name,
        }
        with subprocess.Popen(
            command, cwd=home, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, encoding="utf-8",
        ) as server:
            signal.alarm(15)
            try:
                check(server, data, client)
            finally:
                signal.alarm(0)
                if server.poll() is None:
                    server.terminate()
                    try:
                        server.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        server.kill()
        if registration:
            if UUID(json.loads(owner.read_text())) != active:
                sys.exit("MCP changed the registration owner")
            if current:
                receipt = data / f"mcp-{app}-initialized.json"
                if UUID(json.loads(receipt.read_text())["id"]) != active:
                    sys.exit("Expected initialization from the current registration")
                expected.add(receipt.name)
        if any((data / "sessions").iterdir()):
            sys.exit("A session record remained after the helper quit")
        if any(fallback.iterdir()) or {p.name for p in data.iterdir()} != expected:
            sys.exit("Unexpected data or credential files")
        status = json.loads((data / "claude-status.json").read_text())
        calls = status["receipt"]["tools"]["get_current_context"]["calls"]
        if status["client"] != client or calls != 1:
            sys.exit("Expected one tool call from the test client")


if len(sys.argv) != 2:
    sys.exit("Usage: python3 scripts/test_mcp_stdio.py path/to/recall")
signal.signal(signal.SIGALRM, timeout)
try:
    executable = Path(sys.argv[1]).absolute()
    for use_flag in (True, False):
        run(executable, use_flag)
    for app, client in (("codex", "codex-mcp-client"), ("claudeDesktop", "claude-ai")):
        for current in (False, True):
            run(executable, True, (app, client, current))
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    sys.exit("Could not start Recall or read a valid MCP response")
print("Recall MCP passed discovery, empty history and stale and current registration checks")
