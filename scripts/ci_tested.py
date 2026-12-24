import json
import os
import re
import subprocess
import sys
import urllib.request

API = "https://api.github.com/"
WORKFLOW = ".github/workflows/ci.yml"
PARTS = {"quick", "build", "tests (a)", "tests (b)", "tests (c)", "tests (d)", "build-lint-test"}


def fetch(path, token=None):
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "ci-tested"}
    if token:
        headers["Authorization"] = "Bearer " + token
    request = urllib.request.Request(API + path, headers=headers)
    with urllib.request.urlopen(request, timeout=20) as response:
        return json.load(response)


def tested_run(get, repo, commit, tree):
    if not all(re.fullmatch(r"[0-9a-f]{40}", value) for value in (commit, tree)):
        return None
    for pull in get(f"repos/{repo}/commits/{commit}/pulls"):
        if not pull["merged_at"] or pull["merge_commit_sha"] != commit:
            continue
        if pull["base"]["ref"] != "main" or pull["base"]["repo"]["full_name"] != repo:
            continue
        head = pull["head"]["sha"]
        runs = get(f"repos/{repo}/actions/runs?event=pull_request&head_sha={head}&per_page=100")
        if runs["total_count"] != len(runs["workflow_runs"]):
            return None
        checks = [
            run
            for run in runs["workflow_runs"]
            if (run["event"], run["path"], run["head_sha"]) == ("pull_request", WORKFLOW, head)
        ]
        unpassed = [
            run["run_started_at"]
            for run in checks
            if (run["status"], run["conclusion"]) != ("completed", "success")
        ]
        for run in checks:
            if (run["status"], run["conclusion"]) != ("completed", "success"):
                continue
            if any(started >= run["run_started_at"] for started in unpassed):
                continue
            jobs = get(f"repos/{repo}/actions/runs/{run['id']}/jobs?filter=latest&per_page=100")["jobs"]
            passed = {job["name"] for job in jobs if job["conclusion"] == "success"}
            others = {job["name"] for job in jobs if job["conclusion"] != "success"}
            if not PARTS <= passed or others - {"package"}:
                continue
            name = f"tested-{tree}"
            found = get(f"repos/{repo}/actions/runs/{run['id']}/artifacts?name={name}")
            for artifact in found["artifacts"]:
                if artifact["name"] == name and artifact["workflow_run"]["id"] == run["id"]:
                    return run["id"]
    return None


def decide(env, tree, get):
    if env.get("GITHUB_EVENT_NAME") != "push" or env.get("GITHUB_REF") != "refs/heads/main":
        return None, "not a push to main"
    if env.get("GITHUB_RUN_ATTEMPT") != "1":
        return None, "a rerun always runs everything"
    try:
        run = tested_run(get, env["GITHUB_REPOSITORY"], env["GITHUB_SHA"], tree)
    except Exception as error:
        return None, f"could not tell ({type(error).__name__}: {error})"
    if run is None:
        return None, "no passing pull request check tested these exact files"
    return run, f"run {run} already passed on these exact files"


def main():
    tree = subprocess.run(
        ["git", "rev-parse", "HEAD^{tree}"], check=True, capture_output=True, text=True
    ).stdout.strip()
    token = os.environ.get("GH_TOKEN")

    def get(path):
        try:
            return fetch(path, token)
        except Exception:
            if not token:
                raise
            return fetch(path)

    run, reason = decide(os.environ, tree, get)
    print(("Skipping the tests: " if run else "Running everything: ") + reason)
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        output.write(f"run={run or ''}\n")


if __name__ == "__main__":
    sys.exit(main())
