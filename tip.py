"""Is a page that doesn't change saved again when somebody goes to another window and back? Only for a throwaway cloud Mac."""
import http.server, json, subprocess, sys, threading, time

import demo
from demo import WORK, say, run, spawn, utc, unix

PAGE = """<!doctype html><title>Garden Shop Checkout</title><h1>Garden Shop Checkout</h1><p>Two watering cans at 21 dollars</p><p>Total: 24 dollars</p>""" + "".join(f"<p>Row {n}: a made-up garden tool with number {n * 37}</p>" for n in range(1, 90))
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
memory, asked = demo.Memory(), []


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(PAGE.encode())

    def log_message(self, *_):
        pass


def front():
    return run("/usr/bin/lsappinfo", "info", "-only", "name", run("/usr/bin/lsappinfo", "front")[1])[1].split("=")[-1].strip('" ')


def busy(seconds):
    until = time.time() + seconds
    while time.time() < until:
        busy.turn += 1
        busy.mouse.ask(f"move {600 + busy.turn % 40} {400 + busy.turn % 30}")
        time.sleep(min(0.5, max(0, until - time.time())))


def go(name):
    run("/usr/bin/open", "-a", name)
    for _ in range(40):
        if front() == name.split("/")[-1]:
            return time.time()
        time.sleep(0.05)
    say("  NOT IN FRONT", name, "but", front())
    return None


def settings(app):
    said = run(WORK / "watch-helper", "menu", app.pid, "Settings")[1]
    time.sleep(0.7)
    return time.time(), f"{said} front {front()}"


def look(since, until):
    page = memory.call("get_timeline", since=utc(since), until=utc(until), limit=200)
    return [(entry.get("windowTitle") or "", unix(entry["startedAt"])) for entry in page["entries"] if entry.get("kind") == "screen"]


def judge(case, since, arrived, until, note="", hands=True):
    busy(max(0, until + 4 - time.time())) if hands else time.sleep(max(0, until + 4 - time.time()))
    seen = look(since, until)
    pages = [at for title, at in seen if "Garden Shop" in title]
    asked.append({"case": case, "since": since, "arrived": arrived, "until": until, "found": bool(pages)})
    say(f"RESULT {case} | page {'FOUND' if pages else 'not found'} | saved {[round(at - (arrived or since), 1) for at in pages]} s after {'arriving' if arrived else 'the start'} | others {sorted({title for title, _ in seen if 'Garden Shop' not in title})} {note}")


def main():
    say(run(demo.BOARD, "access")[1])
    app = demo.start_app()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    (WORK / "Shopping notes.txt").write_text("Made-up shopping notes. Buy seeds, gloves and a small shovel for the garden.\n")
    run("/usr/bin/open", "-a", "TextEdit", WORK / "Shopping notes.txt")
    time.sleep(8)
    spawn(WORK / "chrome.log", CHROME, "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", f"--user-data-dir={WORK / 'chrome'}", f"http://127.0.0.1:{server.server_address[1]}/")
    opened = time.time()
    time.sleep(20)
    say("OPENED front", front(), "saved so far", [(title, round(at - opened, 1)) for title, at in look(opened - 15, time.time())])
    say(demo.lines("Screen text"))
    busy.mouse, busy.turn = demo.Talker("mouse", demo.BOARD, "mouse"), 0
    busy(max(0, opened + 75 - time.time()))
    for _ in range(3):
        since = time.time()
        judge("1 nobody switches, mouse moves", since, None, since + 15)
    for stay in (1, 3, 5, 10, 3, 5, 1, 10, 5, 3, 1, 10, 3, 5, 3, 5):
        left = go("TextEdit")
        since = (left or time.time()) + 0.2
        busy(max(0, (left or time.time()) + stay - time.time()))
        arrived = go("Google Chrome")
        judge(f"2 TextEdit for {stay} s, mouse moves", since, arrived, (arrived or time.time()) + 15, f"really {arrived - left:.1f} s" if arrived and left else "SWITCH FAILED")
    for stay in (3, 10, 10):
        since, said = settings(app)
        busy(stay)
        arrived = go("Google Chrome")
        judge(f"3 Recall's Settings for {stay} s", since, arrived, (arrived or time.time()) + 15, said)
    for _ in range(3):
        since = time.time()
        time.sleep(2)
        said = run(WORK / "watch-helper", "keys", "down,down,down,down,down,down")[1]
        judge("4 scrolled a little, mouse moves", since, None, since + 20, f"{said} front {front()}")
    say("ALL AGAIN AT THE END")
    for one in asked:
        pages = [at for title, at in look(one["since"], one["until"]) if "Garden Shop" in title]
        if bool(pages) != one["found"]:
            say("  CHANGED LATER", one["case"], bool(pages))
    everything = look(opened - 15, time.time())
    say("ALL SAVED", [(title[:24], round(at - opened, 1)) for title, at in everything][:60])
    for case in dict.fromkeys(one["case"] for one in asked):
        mine = [one["found"] for one in asked if one["case"] == case]
        say(f"COUNT {case}: found {sum(mine)} of {len(mine)}")


if __name__ == "__main__":
    code = 1
    try:
        main()
        code = 0
    except Exception as error:
        demo.trouble("the run", error)
        say("  STATUS", demo.state().get("sources"))
    finally:
        for child in demo.children:
            demo.end(child)
    sys.exit(code)
