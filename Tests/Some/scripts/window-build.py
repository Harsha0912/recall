import os, pathlib, re, shutil, subprocess, sys, time

SOURCE = os.environ.get("WINDOW_READS_SOURCE", "https://github.com/Harsha0912/recall.git")
if len(sys.argv) != 2 or not re.fullmatch("[0-9a-f]{40}", sys.argv[1]):
    sys.exit("window-build.py <commit>")
if os.environ.get("GITHUB_ACTIONS") != "true" or not os.environ.get("RUNNER_TEMP"):
    sys.exit("Only for a cloud Mac.")
room, commit, began, good = pathlib.Path(os.environ["RUNNER_TEMP"]) / "window-build", sys.argv[1], time.time(), False
place = room / "after"
place.mkdir(parents=True)
try:
    subprocess.run(["git", "fetch", "-q", "--depth", "1", SOURCE, commit], check=True, timeout=300)
    subprocess.run(["git", "archive", "-o", str(room / "after.tar"), commit], check=True, timeout=300)
    subprocess.run(["tar", "-xf", str(room / "after.tar"), "-C", str(place)], check=True, timeout=300)
    done = subprocess.run(
        ["swift", "build", "-c", "release", "-Xswiftc", "-enable-testing", "--product", "WindowReads",
         "--disable-keychain", "--cache-path", str(room / "cache")],
        cwd=place, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=1800)
    good = done.returncode == 0 and (place / ".build/release/WindowReads").exists()
    if not good:
        print("\n".join([x for x in done.stdout.splitlines() if "error:" in x][:20]))
except (subprocess.SubprocessError, OSError) as error:
    print("NOT FINISHED:", type(error).__name__, str(error)[:300])
finally:
    shutil.rmtree(room, ignore_errors=True)
print("PASS" if good else "FAIL", f"{commit} builds, {time.time() - began:.0f} s, nothing measured")
print(f"CHECKS: 1 ran, {0 if good else 1} failed", flush=True)
sys.exit(0 if good else 1)
