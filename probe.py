import base64, collections, json, os, pathlib, random, re, subprocess, sys, threading, time

SECONDS, SETTLE, MOST = 7, 300, 480
TOPICS = [
    ("keeps the garden gate from squeaking", "What stops the noisy door outside?"),
    ("dries wet hiking boots overnight", "How do I get soaked shoes ready by morning?"),
    ("sorts family photos by the year they were taken", "What puts old pictures in order of time?"),
    ("warns when the freezer door stays open", "What tells me the ice box isn't shut?"),
    ("waters the tomatoes while nobody is home", "What looks after vegetables during a trip?"),
    ("reads bedtime stories to small children", "What tells tales to kids at night?"),
    ("finds the cheapest train to the coast", "How do I travel to the sea for little money?"),
    ("cleans coffee stains from white shirts", "What removes brown spots from clothes?"),
    ("counts the birds that visit the balcony", "What keeps track of feathered guests?"),
    ("tunes an old piano in ten minutes", "What gets a keyboard instrument in key?"),
    ("folds paper boats without any help", "What makes little ships from sheets?"),
    ("charges bicycle lamps from sunlight", "What powers bike lights with solar energy?"),
    ("shows which bridge is closed for repairs", "How do I learn that a river crossing is shut?"),
    ("mixes paint to match a faded wall", "What gets the right color for an old room?"),
    ("wakes heavy sleepers with the smell of toast", "What gets people out of bed using food?"),
    ("measures how much snow is on the roof", "What checks the winter load on a house?"),
    ("teaches parrots to say good morning", "What trains talking birds to greet people?"),
    ("repairs cracked phone screens with glue", "What fixes broken glass on a mobile?"),
    ("plans a menu from leftovers in the fridge", "What cooks with food that's still there?"),
    ("hides cables behind the bookshelf", "What makes wires at home invisible?"),
    ("translates road signs while driving abroad", "What explains traffic boards in other countries?"),
    ("cuts hedges into the shape of animals", "What trims bushes to look like creatures?"),
    ("polishes silver spoons in one minute", "What makes shiny cutlery fast?"),
    ("tells campers when a storm is near", "What warns people in tents about bad weather?"),
    ("keeps bread fresh for nine days", "How does a loaf stay soft for over a week?"),
    ("maps every bench in the city park", "Where can I look up places to sit outdoors?"),
    ("turns old jeans into sturdy bags", "What reuses worn trousers to carry things?"),
    ("answers the door when hands are full", "What opens for me while I hold shopping?"),
    ("grinds coffee beans before sunrise", "What prepares a hot morning drink early?"),
    ("paints tiny portraits on eggshells", "What makes small pictures of faces?"),
    ("lifts heavy boxes up the stairs", "What carries weight between floors?"),
    ("writes thank-you letters to grandparents", "What sends gratitude to elderly relatives?"),
    ("catches mice without hurting them", "How do I get rid of rodents gently?"),
    ("explains board games to beginners", "What teaches unskilled players the rules?"),
    ("stops babies from crying on planes", "What calms infants during a flight?"),
    ("finds lost keys under the sofa", "What locates missing things below furniture?"),
    ("builds sandcastles with four towers", "What makes forts at the beach?"),
    ("bakes gluten-free pizza in a pan", "What cooks Italian food without wheat?"),
    ("measures the depth of a lake", "How do I learn how far down the water goes?"),
    ("reminds drivers to check their tires", "What tells motorists to look at the wheels?"),
]
LINES = ["The team meets again on Thursday.", "Please add your notes below this list.", "Nothing else changed since last week.", "The next review is planned for spring.", "Two people asked for a printed copy.", "Shipping takes about four days.", "The old manual stays online until summer.", "Questions go to the front desk."]


def say(*parts):
    print(*parts, flush=True)


work, app, last, run = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]) / "Contents/MacOS", float(sys.argv[3]), int(sys.argv[4])
data = work / "data"
data.mkdir(mode=0o700)
env = dict(os.environ, RECALL_DATA_DIR=str(data), RECALL_MODELS_DIR=str(work / "models"), RECALL_KEYCHAIN_SERVICE="invalid.recall.probe.words")
system = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.osversion"], capture_output=True, text=True).stdout.strip()
for name, content in {"lock-check": {"build": system, "learnedAt": "2026-12-22T00:00:00Z"}, "config": {"server": {"enabled": True, "port": 48761}}, "control": {"paused": False, "callMode": False, "visualRecordEnabled": True}, "onboarding": {"skipped": ["accessibility", "screenRecording", "microphone"]}}.items():
    (data / f"{name}.json").write_text(json.dumps(content))
    (data / f"{name}.json").chmod(0o600)
pipes = dict(stdin=subprocess.PIPE, stdout=subprocess.PIPE)
running = []


def start(*command, **more):
    running.append(subprocess.Popen([str(one) for one in command], env=env, text=True, bufsize=1, **more))
    return running[-1]


def stop(code):
    for one in running:
        one.kill()
    say("PROBE END", code)
    os._exit(code)


def guard():
    time.sleep(max(1, last - time.time()))
    say("STUCK, ended by the guard")
    stop(6)


def status(begins=""):
    try:
        return [one for one in json.loads((data / "app-status.json").read_text()).get("sources") or [] if one.startswith(begins)]
    except (OSError, ValueError):
        return []


def waiting():
    found = re.search(r"(\d+) indexed, (\d+) waiting", " ".join(status("Meaning index")))
    return int(found[2]) if found else None


threading.Thread(target=guard, daemon=True).start()
start(app / "RecallApp", stdin=subprocess.DEVNULL, stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT)
time.sleep(10)
window = start(work / "Pages.app/Contents/MacOS/Pages", stderr=subprocess.DEVNULL, **pipes)
window.stdout.readline()
shows = behind = 0


def show(title, text):
    global shows, behind
    shows += 1
    window.stdin.write(" ".join(["show", str(shows), *(base64.b64encode(one.encode()).decode() for one in (title, text))]) + "\n")
    behind += window.stdout.readline().split()[3] != "1"


show("Notes", "Nothing on this page.")
for _ in range(90):
    if status("Screen text: recording"):
        break
    time.sleep(1)
if running[0].poll() is not None or not status("Screen text: recording"):
    say("APP NOT RECORDING", status()[:4], (work / "app.log").read_text()[-1000:])
    stop(5)
time.sleep(5)

dice, names, pages = random.Random(500 + run), set(), []
order = list(range(len(TOPICS)))
dice.shuffle(order)
for index in order:
    while True:
        name = "".join(dice.choice(["bra", "vel", "tor", "mon", "kes", "dri", "pal", "zun", "fer", "lod"]) for _ in range(2)).capitalize() + dice.choice(["mex", "tik", "dal", "vor", "nix", "bun"])
        version = f"{dice.randint(2, 9)}.{dice.randint(11, 48)}.{dice.randint(2, 9)}"
        if not names & {name, version}:
            break
    names |= {name, version}
    topic, question = TOPICS[index]
    kind = "long" if index % 2 == run % 2 else "short"
    around = dice.sample(LINES, 6) if kind == "long" else []
    show(f"{name} notes", "\n".join([f"Release notes for {name}", *around[:3], f"{name} {version} {topic}.", *around[3:]]))
    pages.append((index, kind, name, version, question))
    time.sleep(SECONDS)
show("Notes", "Nothing on this page.")
done = time.time()
say("PAGES SHOWN", len(pages), "seconds each", SECONDS, "not in front", behind)
while time.time() - done < SETTLE or (waiting() != 0 and time.time() - done < MOST and last - time.time() > 240):
    time.sleep(3)
say("ASKING", round(time.time() - done), "s after the last page,", status("Meaning index"), status("Screen text"))

tool, number, errors = start(app / "recall", "mcp", stderr=subprocess.DEVNULL, **pipes), 0, collections.Counter()


def ask(method, params):
    global number
    number += 1
    tool.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
    while True:
        answer = json.loads(tool.stdout.readline())
        if answer.get("id") == number:
            return answer


def call(name, **arguments):
    reply = ask("tools/call", {"name": name, "arguments": arguments}).get("result") or {}
    text = " ".join(one.get("text", "") for one in reply.get("content", []))
    if reply.get("isError") or not text:
        errors[f"{name}: {text}"[:150]] += 1
    try:
        return json.loads(text)
    except ValueError:
        errors[f"{name}: no JSON"] += 1
        return {}


def place(reply, name):
    for at, one in enumerate(reply.get("results") or [], 1):
        if name in json.dumps(one):
            return at, one
    return 0, {}


def which(one):
    text = json.dumps(one)
    return next((str(index) + kind[0] for index, kind, name, _, _ in pages if name in text), "other")


def how(one):
    return "/".join([one.get("match", "?"), "weak" if one.get("weak") else "ok", "+".join(one.get("matched") or []) or "no word"])


ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "probe", "version": "1"}})
tool.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
first = call("search", q=pages[0][2], limit=20)
say("SEARCH FIELDS", sorted(first), [sorted(one) for one in (first.get("results") or [])[:1]])
sums = collections.defaultdict(collections.Counter)
for index, kind, name, version, question in pages:
    named = version in json.dumps(call("search", q=name, limit=20)) and version in json.dumps(call("ask", q=f"Which version of {name} did I just see?"))
    five, twenty, words = call("ask", q=question), call("ask", q=question, limit=20), call("search", q=question, limit=20)
    meaning = call("search", q=question, mode="meaning", limit=20)
    at = {key: place(reply, name) for key, reply in (("five", five), ("twenty", twenty), ("meaning", meaning), ("search", words))}
    group = "not recorded" if not named else "first five" if at["five"][0] else "place 6 to 20" if at["twenty"][0] else "not in 20"
    sums[kind][group] += 1
    if named:
        sums[kind]["meaning first five" if 0 < at["meaning"][0] < 6 else "meaning 6 to 20" if at["meaning"][0] else "meaning none"] += 1
        sums[kind]["search found"] += at["search"][0] > 0
    say("PAGE", index, kind, name, group, "|", " ".join(f"{key}={found[0]}/{len(reply.get('results') or [])}" for (key, found), reply in zip(at.items(), (five, twenty, meaning, words))), "|", how(at["twenty"][1]) if at["twenty"][0] else "-", "| note:", (meaning.get("note") or "none")[:70])
    if named and group != "first five":
        say("  FIRST FIVE", "; ".join(f"{which(one)} {how(one)}" for one in (five.get("results") or [])[:5]))
for kind, sum in sorted(sums.items()):
    say("SUM", kind, dict(sum))
say("AFTER", status("Meaning index"), "not in front", behind, "errors", dict(errors))
stop(0)
