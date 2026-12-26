import os, pathlib, sqlite3, subprocess

if os.environ.get("RECALL_CLOUD_JOB") != "1" or os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
SERVICE, CLIENT = "kTCCServiceMicrophone", "com.google.Chrome"
db = sqlite3.connect(pathlib.Path.home() / "Library/Application Support/com.apple.TCC/TCC.db", timeout=20)
names = [row[1] for row in db.execute("pragma table_info(access)")]
rows = [dict(zip(names, row)) for row in db.execute("select * from access where service = ? and auth_value = 2", (SERVICE,))]
if not rows:
    raise SystemExit("NO MICROPHONE ENTRY to follow")
new = {**rows[0], "client": CLIENT, "client_type": 0, "csreq": None}
with db:
    db.execute(f"insert or replace into access ({','.join(names)}) values ({','.join('?' * len(names))})", [new[name] for name in names])
db.close()
subprocess.run(["/usr/bin/killall", "tccd"], capture_output=True)
print("MICROPHONE FOR CHROME given on this test Mac")
