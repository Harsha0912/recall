import json
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


PROTOCOL = "2025-11-25"
TOOLS = {
    "get_current_context", "search", "get_timeline", "get_transcript",
    "get_digest", "get_web_searches", "get_recent_activity", "get_recent_errors",
}


def request(server, method, params):
    message = {"jsonrpc": "2.0", "id": method, "method": method, "params": params}
    server.stdin.write(json.dumps(message) + "\n")
    server.stdin.flush()
    reply = json.loads(server.stdout.readline())
    if reply["jsonrpc"] != "2.0" or reply["id"] != method or "error" in reply:
        sys.exit(f"Invalid MCP response to {method}")
    return reply["result"]


def check(server, data):
    info = request(server, "initialize", {
        "protocolVersion": PROTOCOL, "capabilities": {},
        "clientInfo": {"name": "recall-smoke", "version": "1"},
    })
    if info["protocolVersion"] != PROTOCOL or info["serverInfo"]["name"] != "recall":
        sys.exit("Unexpected MCP server or protocol")
    if not isinstance(info["capabilities"]["tools"], dict):
        sys.exit("Missing MCP tools capability")
    server.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
    tools = request(server, "tools/list", {})["tools"]
    if {tool["name"] for tool in tools} != TOOLS or len(tools) != len(TOOLS):
        sys.exit("Unexpected Recall tools")
    prompts = request(server, "prompts/list", {})["prompts"]
    if "standup" not in {prompt["name"] for prompt in prompts}:
        sys.exit("Missing Recall standup prompt")
    result = request(server, "tools/call", {"name": "get_current_context", "arguments": {}})
    item, = result["content"]
    if (result["isError"] is not True or item["type"] != "text"
            or not item["text"].startswith(f'Recall had not recorded anything in "{data}"')):
        sys.exit("Expected an empty history in the temporary data folder")
    server.stdin.close()
    if server.stdout.read() or server.wait() != 0:
        sys.exit("Unexpected MCP output or exit status")


def timeout(signum, frame):
    sys.exit("MCP smoke test timed out")


def run(executable, use_flag):
    with tempfile.TemporaryDirectory() as home:
        data = Path(home) / "empty history"
        fallback = Path(home) / "unused"
        data.mkdir(mode=0o700)
        fallback.mkdir(mode=0o700)
        command = [executable, "mcp"]
        if use_flag:
            command += ["--data-dir", data]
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
                check(server, data)
            finally:
                signal.alarm(0)
                if server.poll() is None:
                    server.terminate()
                    try:
                        server.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        server.kill()
        if any(fallback.iterdir()) or {p.name for p in data.iterdir()} != {"claude-status.json"}:
            sys.exit("Unexpected data or credential files")
        status = json.loads((data / "claude-status.json").read_text())
        calls = status["receipt"]["tools"]["get_current_context"]["calls"]
        if status["client"] != "recall-smoke" or calls != 1:
            sys.exit("Expected one tool call from the test client")


if len(sys.argv) != 2:
    sys.exit("Usage: python3 scripts/test_mcp_stdio.py path/to/recall")
signal.signal(signal.SIGALRM, timeout)
try:
    for use_flag in (True, False):
        run(Path(sys.argv[1]).absolute(), use_flag)
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    sys.exit("Could not start Recall or read a valid MCP response")
print("Recall MCP passed discovery and empty history via --data-dir and RECALL_DATA_DIR")
