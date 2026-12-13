import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

BRANCH = "refs/heads/beads-live"
REMOTE = "refs/remotes/origin/beads-live"
ISSUES = ".beads/issues.jsonl"


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def git(*args, payload=None, env=None):
    return subprocess.run(["git", *args], input=payload, check=True,
                          stdout=subprocess.PIPE, env=env).stdout


def records(raw):
    result = {}
    for line in raw.splitlines():
        row = json.loads(line)
        key = row["id"]
        check(row.get("_type") == "issue" and key not in result and
              re.fullmatch(r"recall-[a-z0-9.]+", key), "Invalid or duplicate task.")
        result[key] = row
    return result


def save(head, data, actor, label, target, folder):
    env = dict(os.environ, GIT_INDEX_FILE=str(folder / "index"),
               GIT_AUTHOR_NAME=actor, GIT_COMMITTER_NAME=actor,
               GIT_AUTHOR_EMAIL=actor + "@users.noreply.github.com",
               GIT_COMMITTER_EMAIL=actor + "@users.noreply.github.com")
    blob = git("hash-object", "-w", "--stdin", payload=data).decode().strip()
    git("read-tree", head, env=env)
    git("update-index", "--add", "--cacheinfo", "100644", blob, ISSUES, env=env)
    tree = git("write-tree", env=env).decode().strip()
    rev = git("commit-tree", tree, "-p", head, "-m", f"board: {label} {target}", env=env).decode().strip()
    try:
        git("push", "origin", rev + ":" + BRANCH)
    except subprocess.CalledProcessError:
        raise SystemExit("Publish unconfirmed. Check the latest board and owner before retrying.")
    print(f"Published {target} on beads-live at {rev[:10]}")


def main():
    cli = argparse.ArgumentParser(description="Read or update Recall's live Beads branch.")
    cmds = cli.add_subparsers(dest="action", required=True)
    for label in ("ready", "list", "blocked", "show", "claim", "note", "block", "resume", "release", "done", "depend"):
        sub = cmds.add_parser(label)
        if label not in ("ready", "list", "blocked"):
            sub.add_argument("id")
        if label in ("note", "block", "resume", "release", "done", "depend"):
            sub.add_argument("text")
    sub = cmds.add_parser("new")
    sub.add_argument("title")
    sub.add_argument("--parent")
    sub.add_argument("--priority", choices=list("01234"), default="2")
    args = cli.parse_args()
    read = args.action in ("ready", "list", "blocked", "show")
    actor = os.environ.get("BEADS_ACTOR", "reader" if read else "")
    check(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,38}", actor),
          "Set BEADS_ACTOR to your public GitHub username.")
    binary = shutil.which("bd")
    check(binary, "Install the Beads CLI first.")
    git("fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "origin", BRANCH + ":" + REMOTE)
    head = git("rev-parse", "--verify", REMOTE).decode().strip()
    original = git("show", head + ":" + ISSUES)
    before = records(original)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        env = dict(HOME=tmp, TMPDIR=tmp, PATH=os.environ["PATH"], BEADS_ACTOR=actor,
                   GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", DO_NOT_TRACK="1")
        (root / ".beads").mkdir()
        (root / ISSUES).write_bytes(original)
        for name in ("config.yaml", "metadata.json"):
            (root / ".beads" / name).write_bytes(git("show", head + ":.beads/" + name))

        def bd(*options):
            result = subprocess.run([binary, *options], cwd=root, env=env, capture_output=True)
            if result.returncode:
                raise SystemExit(result.stderr.decode(errors="replace").strip() or "Beads rejected this action.")
            return result.stdout

        bd("init", "--init-if-missing", "--skip-agents", "--skip-hooks")
        bd("import")
        target = getattr(args, "id", None)
        if target:
            check(target in before, "Unknown task.")
        if read:
            options = [target] if target else ["--all", "--limit", "0"] if args.action == "list" else []
            print(bd(args.action, *options).decode().rstrip())
            return
        if args.action == "new":
            parent = []
            if args.parent:
                check(args.parent in before, "Unknown parent.")
                parent = ["--parent", args.parent]
            target = json.loads(bd("create", "--title", args.title, "-t", "task", "-p",
                                   args.priority, *parent, "--json"))["id"]
            check(target not in before, "Task ID already exists.")
        else:
            row = before[target]
            owner = row.get("assignee")
            check(not owner or owner == actor, "Another agent owns this task.")
            check(row["status"] != "closed", "Task already closed.")
            if args.action in ("claim", "resume", "done"):
                check(not any(d["type"] == "blocks" and before[d["depends_on_id"]]["status"] != "closed"
                              for d in row.get("dependencies", [])), "Open dependency.")
            if args.action == "claim":
                check(row["status"] in ("open", "in_progress"), "Resolve blockers before claiming.")
                check(row["status"] == "in_progress" or any(t["id"] == target for t in
                      json.loads(bd("ready", "--limit", "0", "--json"))), "Task is not ready.")
                bd("update", target, "--claim")
            else:
                check(owner == actor, "Claim the task first.")
                check(args.text.strip(), "A public note or blocking ID is required.")
                if args.action == "release":
                    check(row["status"] == "in_progress", "Resolve the block before release.")
                    bd("update", target, "--append-notes", args.text)
                    bd("unclaim", target, "--if-assignee", actor)
                elif args.action == "done":
                    check(row["status"] == "in_progress", "Resume the task before closing.")
                    bd("close", target, "--reason", args.text)
                elif args.action == "depend":
                    check(args.text in before, "Unknown blocker.")
                    bd("dep", "add", target, args.text)
                else:
                    flags = {"note": [], "block": ["--status", "blocked"],
                             "resume": ["--status", "in_progress"]}[args.action]
                    if args.action == "resume":
                        check(row["status"] == "blocked", "Only blocked tasks can resume.")
                    bd("update", target, *flags, "--append-notes", args.text)
                    if args.action == "resume":
                        bd("update", target, "--claim")
        bd("export", "-o", "result.jsonl")
        exported = records((root / "result.jsonl").read_bytes())
        check(set(exported) == set(before) | {target}, "Export changed the task set.")
        new = exported[target]
        if args.action == "claim":
            check(new.get("assignee") == actor and new["status"] == "in_progress", "Claim failed.")
        if args.action == "release":
            check(not new.get("assignee") and new["status"] == "open", "Release failed.")
        if before.get(target) == new:
            print("No changes.")
            return
        encoded = json.dumps(new, ensure_ascii=False, separators=(",", ":")).encode()
        check(b"/Users/" not in encoded and b"/home/" not in encoded, "Remove private paths.")
        lines = [encoded if json.loads(line)["id"] == target else line for line in original.splitlines()]
        if target not in before:
            lines.append(encoded)
        save(head, b"\n".join(lines) + b"\n", actor, args.action, target, root)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Command stopped with exit code {error.returncode}.")
