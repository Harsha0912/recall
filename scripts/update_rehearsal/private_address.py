import functools
import http.server
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import ssl
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("rehearse", HERE / "rehearse.py")
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)
results, hits = [], []


def check(name, good, detail=""):
    results.append((bool(good), name))
    print(f"{'ok  ' if good else 'FAIL'} {name}  {str(detail)[:700]}", flush=True)


class Site(http.server.SimpleHTTPRequestHandler):
    def log_message(self, form, *args):
        pass

    def do_GET(self):
        hits.append(("https://" + self.headers.get("Host", "?") + self.path, self.headers.get("User-Agent", "")[:60]))
        if self.server.real:
            self.send_error(404)
        else:
            super().do_GET()


def trust(work, *names):
    ssl_tool = "/usr/bin/openssl"
    r.run(ssl_tool, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "5", "-subj", "/CN=Practice Root", "-addext", "keyUsage=critical,keyCertSign", "-addext", "basicConstraints=critical,CA:TRUE",
          "-keyout", work / "root.key", "-out", work / "root.pem")
    r.run(ssl_tool, "req", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={names[0]}", "-keyout", work / "site.key", "-out", work / "site.csr")
    (work / "site.ext").write_text("subjectAltName=" + ",".join("DNS:" + n for n in names) + "\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n")
    r.run(ssl_tool, "x509", "-req", "-in", work / "site.csr", "-CA", work / "root.pem", "-CAkey", work / "root.key", "-CAcreateserial", "-days", "5",
          "-extfile", work / "site.ext", "-out", work / "site.pem")


def fetch(work, url):
    try:
        return r.run(work / "fetch", url, check=False, timeout=30).stdout.strip()
    except subprocess.TimeoutExpired:
        return "TIMED OUT"


def add_trust(work, url):
    print("     before:", fetch(work, url))
    add = ["sudo", "security", "add-trusted-cert", "-d", "-r", "trustRoot", "-k", "/Library/Keychains/System.keychain", work / "root.pem"]
    rule = "UPDATE rules SET class=(SELECT class FROM rules WHERE name='allow'), type=type, kofn=NULL, timeout=NULL, flags=0, tries=0 WHERE name='com.apple.trust-settings.admin';"
    ways = {
        "directly": [],
        "after authorizationdb": [["sudo", "security", "authorizationdb", "write", "com.apple.trust-settings.admin", "allow"]],
        "after a changed rule": [["sudo", "sqlite3", "/var/db/auth.db", rule], ["sudo", "killall", "authd"]],
    }
    for name, steps in ways.items():
        for argv in [*steps, add]:
            try:
                done = r.run(*argv, check=False, timeout=25)
                print("    ", name, argv[1:4], done.returncode, (done.stdout + done.stderr).strip()[-200:])
            except subprocess.TimeoutExpired:
                print("    ", name, argv[1:4], "TIMED OUT")
        r.run("sudo", "killall", "trustd", check=False)
        time.sleep(3)
        said = fetch(work, url)
        print("    ", name, "fetch says", said)
        if said == "404":
            return
    raise SystemExit("this Mac doesn't trust the practice certificate")


def serve(work, folder, port, real):
    server = http.server.ThreadingHTTPServer(("" if real else "127.0.0.1", port), functools.partial(Site, directory=str(folder)))
    server.real = real
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(work / "site.pem", work / "site.key")
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()


def reopen():
    pid = r.status().get("pid")
    r.cli("quit", "--app-only", wait=40)
    r.until(lambda: not any("RecallApp" in c for c in r.processes().values()), 30)
    r.run("open", r.APP)
    if not r.until(lambda: r.ready(skip=pid), 60):
        raise SystemExit(f"Recall did not start again: {r.status()}")


def asked(since):
    return [url for url, _ in hits[since:]]


def main():
    r.guard()
    work = Path("/private/tmp/recall-rehearsal")
    work.mkdir()
    (work / "serve").mkdir()
    private = r.PRIVATE.split("//")[1].split(":")[0]
    r.run("swiftc", HERE / "fetch.swift", "-o", work / "fetch", timeout=200)
    trust(work, private, "github.com")
    r.run("sudo", "sh", "-c", f"printf '\\n127.0.0.1 {private}\\n' >> /etc/hosts; dscacheutil -flushcache; killall -HUP mDNSResponder")
    serve(work, work / "serve", r.PORT, False)
    add_trust(work, r.PRIVATE + "/nothing")
    serve(work, work / "serve", 443, True)
    print("     both servers are up", flush=True)
    r.build(work)
    r.run("ditto", "-c", "-k", "--keepParent", work / "base.app", r.ROOT / "Recall-test-only.zip")
    rig = r.Rig(work)
    rig.certificates()
    r.run("sudo", "sh", "-c", "printf '\\n127.0.0.1 github.com\\n' >> /etc/hosts; dscacheutil -flushcache; killall -HUP mDNSResponder")
    seen = [fetch(work, url) for url in (r.REAL, r.PRIVATE + "/nothing")]
    check("both stand-in servers answer over trusted https", seen == ["404", "404"], seen)

    old = rig.make("old", r.OLD)
    broken = rig.make("crash", r.BROKEN_NEW, program=r.ABORT)
    good = rig.make("good", r.GOOD_NEW)
    info = plistlib.loads((old / "Contents/Info.plist").read_bytes())
    check("the app has the real address inside", info["SUFeedURL"] == r.REAL, info["SUFeedURL"])
    rig.publish(broken, r.BROKEN_NEW)

    print("\n== 1. Without the setting")
    r.prepare(rig, old, good)
    rig.allow_keys(old, broken, good)
    whole = r.run("codesign", "-d", "--verbose=4", r.APP).stderr
    start, history = len(hits), r.keep()["history"]
    said = r.click(40)
    check("it asks the real address and only that one", asked(start) and set(asked(start)) == {r.REAL}, asked(start))
    check("it stays on 1.0.1", r.installed() == r.OLD, said)

    print("\n== 2. With the setting: a version that crashes")
    r.run("defaults", "write", r.BUNDLE, "SUFeedURL", r.PRIVATE + "/appcast.xml")
    reopen()
    start, began, pid = len(hits), time.time(), r.status().get("pid")
    said = r.click(60)
    r.until(lambda: r.way_back() and r.ready(skip=pid) and r.installed() == r.OLD, 420)
    back = time.time() - began
    urls = asked(start)
    check("it asks the private address and never the real one", urls and all(u.startswith(r.PRIVATE) for u in urls), urls)
    check("it downloaded 1.0.2 from there", any(u.endswith("1.0.2.zip") for u in urls))
    check("it went back to 1.0.1", (r.way_back() or {}).get("outcome") == "went-back" and r.installed() == r.OLD, r.way_back())
    print(f"     back after {back:.0f} s; said: {said[-300:]}")
    check("it is byte for byte the signed copy from before", "CDHash=" + whole.split("CDHash=")[1][:40] in r.run("codesign", "-d", "--verbose=4", r.APP).stderr)
    check("the history is all there and the pause is kept", r.keep()["history"] == history and json.loads((r.DATA / "control.json").read_text()).get("paused") is True, history)

    print("\n== 3. With the setting: a good version")
    r.until(lambda: not any("update-guard" in c for c in r.processes().values()), 60)
    rig.publish(good, r.GOOD_NEW)
    start = len(hits)
    said = r.click(100)
    r.until(lambda: r.installed() == r.GOOD_NEW and r.ready(), 60)
    urls = asked(start)
    check("it takes 1.0.3 from the private address", r.installed() == r.GOOD_NEW and any(u.endswith("1.0.3.zip") for u in urls) and all(u.startswith(r.PRIVATE) for u in urls), urls)
    check("the history is all there after the update", r.keep()["history"] == history, said[-300:])
    r.until(lambda: not any("update-guard" in c for c in r.processes().values()), 60)

    print("\n== 4. The setting removed again")
    r.run("defaults", "delete", r.BUNDLE, "SUFeedURL")
    reopen()
    start = len(hits)
    said = r.click(40)
    check("it asks the real address again and only that one", asked(start) and set(asked(start)) == {r.REAL}, asked(start))
    print("     said:", said[-300:])
    check("nothing of the setting is left", r.run("defaults", "read", r.BUNDLE, "SUFeedURL", check=False).returncode != 0)
    r.stop()


try:
    main()
except (SystemExit, Exception) as error:
    check("the check ran to its end", False, repr(error)[-1500:])
    print("     ", r.status(), asked(0)[-6:])
bad = [name for good, name in results if not good]
print(f"\n== {len(results) - len(bad)} of {len(results)} checks good")
for name in bad:
    print("FAIL", name)
print("PASSED" if not bad else "NOT PASSED")
sys.exit(bool(bad))
