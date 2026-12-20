import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import signal
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
SWIFT = ROOT / "Tests/RecallServerTests/ProviderNeutralSearchTests.swift"
RUNTIME = runpy.run_path(str(ROOT / "scripts/verify-screen-images.py"))
NODE = shutil.which("node")
PYTHON = HERE / ".proof-venv/bin/python"
FILTER = "ProviderNeutralSearchTests/providerNeutralSearchLoop"


def require(value, reason):
    if not value:
        raise ValueError(reason)


def check_child(process):
    if process.poll() is not None:
        raise ValueError("Swift did not start the generated library")


def interrupt(*_):
    raise KeyboardInterrupt()


def compiler_output(stream):
    limit = 32 * 1024 * 1024
    with stream:
        output = stream.read(limit + 1)
        if len(output) > limit:
            while stream.read(65536):
                pass
            raise ValueError("Compiler output limit")
        return output.decode(errors="replace")


def run_clients(exchange, scratch, receipt):
    with RUNTIME["children"].group(
        receipt["cleanup"], "clients", [NODE, HERE / "drivers/roundtrip.mjs", exchange],
        cwd=HERE,
        env={
            "HOME": str(scratch / "home"), "TMPDIR": str(scratch / "tmp") + "/",
            "PATH": "/usr/bin:/bin",
        },
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
    ) as process:
        data, _ = process.communicate(timeout=80)
        require(process.returncode == 0, "The network rehearsal failed")
        result = json.loads(data)
        require(result["passed"] and result["python"]["passed"], "Missing SDK proof")
        require(result["speech"] == receipt["speech"] == result["python"]["speech"],
                "Scope mismatch")
        receipt["result"] = result


def execute(speech):
    receipt = {"cleanup": {}, "speech": speech}
    exchange = Path("/private/tmp") / ("recall-search-" + secrets.token_hex(8))
    exchange.mkdir(mode=0o700)
    try:
        with RUNTIME["workspace"](receipt) as scratch:
            for name in ("tmp", "home", "data", "models"):
                (scratch / name).mkdir(mode=0o700)
            env = RUNTIME["build_environment"](scratch)
            env.pop("RECALL_GENERATED_IMAGE_LOOP")
            env["RECALL_GENERATED_SEARCH_LOOP"] = str(exchange)
            if speech:
                env["RECALL_GENERATED_SEARCH_SPEECH"] = "1"
            profile = RUNTIME["swift_profile"](scratch)
            profile += f'(allow file-read* file-write* (subpath "{exchange}"))'
            cmd = [
                "/usr/bin/sandbox-exec", "-p", profile, "/usr/bin/swift", "test",
                "-j", "6", "--disable-sandbox", "--disable-index-store", "--skip-update",
                "--force-resolved-versions", "--no-parallel", "--filter", FILTER,
            ]
            with ThreadPoolExecutor(max_workers=1) as reader:
                with RUNTIME["children"].group(
                    receipt["cleanup"], "swift", cmd, cwd=ROOT, env=env,
                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                ) as process:
                    log = reader.submit(compiler_output, process.stdout)
                    try:
                        until = time.monotonic() + 1500
                        while not (exchange / "ready.json").is_file():
                            check_child(process)
                            require(time.monotonic() < until, "Swift build timed out")
                            time.sleep(0.1)
                        check_child(process)
                        run_clients(exchange, scratch, receipt)
                        require(process.wait(timeout=25) == 0, "The Swift process failed")
                    finally:
                        (exchange / "stop").touch(mode=0o600, exist_ok=True)
            text = re.sub(r"\x1b\[[0-9;]*m", "", log.result())
            require("Test providerNeutralSearchLoop() passed after" in text, "Fixture did not run")
            require("recorded an issue" not in text and " skipped" not in text, "Fixture incomplete")
    finally:
        shutil.rmtree(exchange)
        receipt["cleanup"]["exchange"] = "removed" if not exchange.exists() else "pending"
    require(
        receipt["cleanup"] == {"workspace": "removed", "exchange": "removed",
                               "swift": "exited", "clients": "exited"},
        "Scratch cleanup incomplete",
    )
    return receipt


def input_hashes():
    inputs = [
        SWIFT, HERE / "run.py", HERE / "package-lock.json", HERE / "package.json",
        HERE / "drivers/python-client.py", ROOT / "scripts/verify-screen-images.py",
        ROOT / "Package.swift", ROOT / "Package.resolved",
        *sorted((HERE / "drivers").glob("*.mjs")),
        *sorted((HERE / "src").glob("*.mjs")), *sorted((HERE / "test").glob("*.mjs")),
        *sorted((ROOT / "scripts/visual_loop").glob("*.py")),
        *sorted((ROOT / "Sources").rglob("*.swift")),
    ]
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}


def main():
    argparse.ArgumentParser(description="Run generated MCP search on loopback only.").parse_args()
    os.umask(0o077)
    for signum in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(signum, interrupt)
    require(sys.platform == "darwin" and os.geteuid() != 0, "Use a non-root Mac account")
    require(NODE and PYTHON.is_file(), "Prepare the two SDKs first")
    require(RUNTIME["has_dependencies"](), "Prepare Swift package dependencies first")
    require((HERE / "node_modules/@modelcontextprotocol/sdk/package.json").is_file(), "Missing SDK")
    pins = input_hashes()
    runs = [execute(False), execute(True)]
    require(input_hashes() == pins, "Rehearsal inputs changed")
    tree = hashlib.sha256(json.dumps(pins, sort_keys=True).encode()).hexdigest()
    pins = {"files": len(pins), "digest": tree}
    print(json.dumps({"generatedOnly": True, "passed": True, "runs": runs, "inputs": pins}))


if __name__ == "__main__":
    main()
