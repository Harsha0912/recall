import collections
import json
import pathlib
import random
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BENCH = ROOT / "bench/search-week"
PROSE = "9fa100e0c13bd8d33ad6b6d02bf58bfe8c4b23da"
START = 1_803_798_000
DAY = 86_400
PAGES = 40
STOP = set(
    "that have been with what when they them just would like your really know something about "
    "because this thing think should okay around actually want going there make take could into "
    "some much from stuff kinda where then also these those does which were right still their able "
    "people even through alright yeah again talking trying very probably kind need more maybe here "
    "only while being having good will than after before over each once both every other same such "
    "said says until since under onto upon".split()
)
FILLERS = ["um", "so", "okay so", "right", "yeah", "I mean", "you know", "well"]
WORK_TALK = [
    "let us look at the {a} before we touch the {b} again",
    "can somebody check whether the {a} still works after the {b} change",
    "the {a} looks fine to me but the {b} is a mess honestly",
    "let me share my screen so you can see the {a}",
    "we talked about the {a} last week and nothing really happened",
    "I will write up the {a} part and send it around tomorrow",
    "what happens to the {b} if we turn the {a} off completely",
    "that is a question for the {a} people, not for us",
    "no I meant the other {a}, the one from the meeting on Monday",
    "the numbers for the {a} do not match the ones for the {b}",
    "we are waiting for somebody to finish the {a} page",
    "it depends on the {a} and on how much time we have for the {b}",
    "I opened the {a} this morning and it took forever to load",
    "we can ship the {a} first and do the {b} later",
    "there is an issue with the {a} but I could not see it here",
    "the customer wanted the {a} and we gave them the {b} instead",
    "can you put the {a} on the list for the next meeting",
    "I am not sure the {a} is worth the effort right now",
    "there was a long thread about the {a} in the channel",
    "we need a decision on the {a} and nobody wants to make it",
]
WORK_LINES = [
    "Update the {a} document with the latest {b} numbers",
    "Discussion about the {a} and what it means for the {b}",
    "Open question: who owns the {a} after the meeting",
    "Reviewed the {a} change, looks good, two small comments",
    "Next step is to compare the {a} with the {b}",
    "Meeting notes: {a}, {b} and the plan for the next release",
    "The {a} should be ready for review by the end of the week",
    "Moved the {b} task to the next release",
    "Please add a comment if the {a} does not match the {b}",
    "Draft of the {a} proposal, not final",
    "See the previous version of the {a} for background",
    "Problem with the {a} reported again, assigned for investigation",
    "Description of the {b} and how it connects to the {a}",
    "Customer request about the {a}, waiting for information",
    "Checked the {b} against last month, no difference",
    "Summary of changes to the {a} since the previous review",
]
WORK_APPS = {
    "Browser": "Bookmarks,Downloads,Extensions,Reading List,Customize Toolbar,Developer Tools,"
    "New Private Window,Notifications,Recently Closed,Translate Page,Accessibility Settings",
    "Chat": "Conversations,Direct Messages,Notifications,Mentions and Reactions,Channel Settings,"
    "Announcements,General Discussion,Random,Workspace Preferences,Integrations,Drafts and Sent",
    "Editor": "Explorer,Source Control,Extensions,Problems,Terminal,Outline,Debug Console,"
    "Configuration,Run and Debug,Repositories,Documentation",
    "Mail": "Inbox,Starred,Important,Scheduled,Drafts,Subscriptions,Categories,Attachments,"
    "Manage Labels,Unsubscribe,Conversation View,Archive",
    "Docs": "Document Outline,Suggesting,Comments,Version History,Accessibility,Presentation Mode,"
    "Paragraph Styles,Insert,Collaborators,Last edited recently",
    "Tracker": "My Issues,Projects,Assignments,Dependencies,Milestones,Description,Attachments,"
    "Subscribers,Activity,Estimates,Priority,Relationships",
}
DETAILS = (
    "lantern copper bridge saddle velvet harvest marble whistle cabin orchard pepper anchor canvas "
    "thunder pocket ribbon glacier basket magnet candle island tunnel feather hammer mirror pillow "
    "rocket shadow silver spiral temple timber tractor valley violet walnut winter zipper blanket "
    "bracket buffer bundle button cactus camel carbon carpet castle cement cherry circus clover "
    "cobalt coffee collar comet coral cotton cradle crystal cushion daisy desert diesel dolphin "
    "domino dragon easel eclipse elbow ember engine fabric falcon fiddle filter flannel flute fossil "
    "fountain galaxy garlic gasket ginger goblet granite gravel guitar gutter hazel helmet hinge "
    "honey hornet igloo indigo jacket jigsaw jungle kettle kitten ladder lagoon lemon lever linen "
    "lizard locker lumber mango maple marker meadow melon mitten monsoon mosaic motor muffin mustard "
    "napkin needle nickel nutmeg oasis olive onion orbit otter oyster paddle panther parade parcel "
    "parrot pasta pebble pelican pencil pigeon pirate piston planet plaster plaza pocketbook poppy "
    "potato powder prairie propeller puddle pulley pumpkin puzzle quarry quartz quilt rabbit radar "
    "raisin ranch raven reef ribcage ripple river robin rubber saddlebag saffron salmon sandal "
    "satchel scarf scooter shovel shutter signal skillet sketch sleeve slipper socket sparrow spatula "
    "sponge squirrel stable stadium stencil stirrup sugar summit sunset swamp syrup tadpole tangerine "
    "teapot tempo thimble thistle ticket tiger toaster tomato topaz torch tortoise towel trailer "
    "trumpet tulip turbine turnip turtle umbrella vanilla velcro vessel vinegar vineyard volcano "
    "waffle wagon wallet walrus warehouse waterfall whale wheat willow window wizard wombat yogurt "
    "arrival balance bargain blessing boundary carriage ceremony champion chapter climate commerce "
    "companion compass concert corridor costume courtyard cushioning daylight delivery departure "
    "diagram distance district doorway drawing education elevator emergency equation evening "
    "exhibition expedition explanation festival formula fortune fragment freight furniture gallery "
    "geography grammar harbour heritage highway horizon household illusion imagination industry "
    "inspection instrument introduction inventory invitation journey keyboardist laboratory landscape "
    "language laundry lecture legend library literature location machinery magazine manuscript "
    "material mechanism medicine membership memorial merchant messenger microscope mineral miracle "
    "mission monument mountain movement mystery narrative neighbour notebook nursery obstacle "
    "operation opponent orchestra ornament package paragraph passenger pattern pavilion peninsula "
    "percentage performance photograph physics pioneer platform poetry portrait possession prediction "
    "preparation principle privilege procedure procession profession property provision publisher "
    "punishment quotation railway rainbow reaction reception reflection remedy reputation residence "
    "resolution restaurant reward ritual routine satellite sculpture season sentence sequence shelter "
    "signpost silence situation skeleton society solution souvenir spectator statue storage stranger "
    "strategy structure substance sunrise surface surgeon surprise symphony telescope territory "
    "theatre theory threshold tournament tradition transport treasure triangle tribute triumph "
    "universe vacancy variety vehicle ventilation verdict vibration victory village vision vocabulary "
    "volunteer voyage wardrobe warrior weather wilderness witness workshop"
).split()
ASIDES = [
    "it reminds me of the {x} and the {y}",
    "somebody compared it to a {x}",
    "that was the {x} example, not the {y} one",
    "the {x} version is still on the old page",
    "we called it {x} {y} back then",
    "look at the {x} part near the {y}",
]
HOME_TALK = [
    "did you ever sort out the {a}, I keep forgetting to ask",
    "my sister had the same trouble with her {a} and the {b}",
    "honestly the {a} can wait until the weekend",
    "I read a whole article on {a} and still do not get it",
    "remind me to call about the {a} when we get back",
    "the {a} was more expensive than the {b} which surprised me",
    "it smells like something happened with the {a}",
    "we could borrow the {a} from the neighbours",
]
HOME_CHAT = [
    "Did anyone move the {a}?",
    "Photos of the {a} are in the album now",
    "Running late, start with the {b} without me",
    "The {a} arrived but the box is open",
    "Thumbs up for the {a}, thumbs down for the {b}",
    "Who wants to help with the {a} on Sunday?",
]
COMMANDS = [
    ("git status", "nothing to commit, working tree clean"),
    ("git pull", "Already up to date"),
    ("ls", "Package Sources Tests docs scripts README"),
    ("swift build", "Build complete, compiling finished without warnings"),
    ("make test", "Executed tests with zero failures, everything finished"),
    ("ssh garden", "Connection closed by remote host, permission problem"),
]
ABSENT = {
    "work": [
        "which helicopter company did the mayor recommend",
        "how many penguins live at the southern research station",
        "what was the name of the opera we saw in Verona",
        "when does the marathon route close the bridge",
        "who painted the ceiling of the chapel",
        "what did the astronaut say about the telescope",
        "where did we bury the time capsule",
        "how deep is the lake behind the monastery",
        "which volcano erupted during the honeymoon",
        "what kind of cheese did the shepherd sell",
        "who won the chess final against the grandmaster",
        "what is the combination of the bicycle padlock",
    ],
    "held": [
        "which submarine sank near the arctic base",
        "how much did the diamond necklace sell for at auction",
        "who directed the documentary about whales",
        "what did the judge decide about the fishing quota",
        "when was the lighthouse automated",
        "which planet has the longest storm",
        "how many violins did the orchestra lose",
        "what does the inscription on the obelisk mean",
        "who smuggled the parrots across the desert",
        "where is the oldest printing press kept",
        "what poison was used in the detective novel",
        "how tall was the circus acrobat",
    ],
}
NONSENSE = ["zarquil", "flimbert", "wexnory", "dropplin", "quistrel", "bramfold", "yentrick", "povelar"]


def bank(name):
    topics, facts = [], []
    for line in (BENCH / name).read_text().splitlines():
        if line.startswith("# "):
            title, terms = line[2:].split(": ", 1)
            topics.append({"name": title, "terms": terms.split(", ")})
        elif line:
            spoken, shown, ask, near, key, *rough = line.split(" | ")
            facts.append(
                {
                    "topic": len(topics) - 1,
                    "spoken": spoken,
                    "shown": shown,
                    "ask": ask,
                    "near": near,
                    "key": key,
                    "rough": rough,
                }
            )
    return topics, facts


class Week:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.screens = []
        self.speech = []
        self.pages = {}

    def fill(self, template, terms):
        first, second = self.rng.sample(terms, 2)
        return template.format(a=first, b=second)

    def aside(self):
        ranks = [int(len(DETAILS) * self.rng.random() ** 1.05) for _ in range(2)]
        first, second = (DETAILS[min(rank, len(DETAILS) - 1)] for rank in ranks)
        return self.rng.choice(ASIDES).format(x=first, y=second)

    def screen(self, at, seconds, page, lines):
        self.screens.append(
            {
                "id": f"s{len(self.screens):05d}",
                "at": at,
                "until": at + seconds,
                "app": page["app"],
                "title": page["title"],
                "url": page["url"],
                "text": "\n".join(lines),
                "page": page["name"],
            }
        )

    def say(self, at, text, stream, echo=0.0):
        seconds = round(max(1.5, len(text.split()) * 0.38), 2)
        speaker = "me" if stream == "mic" else f"speaker {self.rng.randint(2, 4)}"
        row = {
            "id": f"a{len(self.speech):05d}",
            "at": round(at, 3),
            "end": round(at + seconds, 3),
            "stream": stream,
            "speaker": speaker,
            "text": text,
            "twin": None,
        }
        self.speech.append(row)
        if stream == "system" and self.rng.random() < echo:
            late = self.rng.choice([0.2, 0.4, 0.7, 1.3, 1.8])
            heard = self.misheard(text) if self.rng.random() < 0.6 else text
            copy = dict(row, id=f"a{len(self.speech):05d}", stream="mic", speaker="me", text=heard)
            copy["at"] = round(at + late, 3)
            copy["end"] = round(row["end"] + late, 3)
            copy["twin"], row["twin"] = row["id"], copy["id"]
            self.speech.append(copy)
        return seconds

    def misheard(self, text):
        words = text.split()
        for _ in range(max(1, len(words) // 10)):
            spot = self.rng.randrange(len(words))
            if self.rng.random() < 0.5 and len(words) > 6:
                del words[spot]
            else:
                words[spot] = self.rng.choice(["the", "a", "then", "it", "of", "and", "is"])
        return " ".join(words)


def spoken_style(rng, text):
    if rng.random() < 0.45:
        text = rng.choice(FILLERS) + " " + text[0].lower() + text[1:]
    return text


def work_week(seed):
    week = Week(seed)
    rng = week.rng
    topics, facts = bank("work.txt")
    common = "meeting,document,customer,release,review,problem,question,information".split(",")
    for number, topic in enumerate(topics):
        for serial in range(PAGES):
            app = rng.choice(list(WORK_APPS))
            name = f"{topic['name']} {rng.choice(topic['terms'])} {serial}"
            lines = [
                week.aside()
                if rng.random() < 0.7
                else week.fill(rng.choice(WORK_LINES), topic["terms"] + common)
                for _ in range(rng.randint(25, 80))
            ]
            week.pages[(number, serial)] = {
                "name": name,
                "app": app,
                "title": f"{name.title()} - {app}",
                "url": f"https://work.example/{number}/{serial}" if app != "Editor" else None,
                "lines": lines,
                "chrome": rng.sample(WORK_APPS[app].split(","), 10),
                "shown": rng.randint(1, 10),
            }
    for index, fact in enumerate(facts):
        fact["mode"] = "audio" if index % 2 == 0 else "screen"
        if fact["mode"] == "screen":
            page = week.pages[(fact["topic"], rng.randrange(PAGES))]
            fact["place"] = rng.randrange(len(page["lines"]))
            page["lines"].insert(fact["place"], fact["shown"])
            fact["page"] = page
    weights = [1 / (rank + 1) ** 0.8 for rank in range(len(topics))]
    rng.shuffle(weights)
    fact_slots = {}
    for fact in facts:
        if fact["mode"] == "audio":
            fact_slots.setdefault((rng.randrange(7), rng.randrange(3)), []).append(fact)
        else:
            fact["visit"] = (rng.randrange(7), rng.randrange(8 * 60) * 60)
    for day in range(7):
        base = START + day * DAY + 9 * 3600
        focus = rng.choices(range(len(topics)), weights, k=3)
        now = base
        while now < base + 9 * 3600:
            number = rng.choice(focus) if rng.random() < 0.7 else rng.choices(range(len(topics)), weights)[0]
            page = week.pages[(number, min(int(rng.expovariate(0.09)), PAGES - 1))]
            now = visit(week, page, now, rng.choice([1, 1, 1, 2, 2, 3]), None)
        for fact in facts:
            if fact["mode"] == "screen" and fact["visit"][0] == day:
                spot = fact["page"]["lines"].index(fact["shown"])
                visit(week, fact["page"], base + fact["visit"][1] + 7, 2, spot)
        for slot, hour in enumerate([10, 13, 16]):
            held = fact_slots.get((day, slot), [])
            number = held[0]["topic"] if held else rng.choice(focus)
            terms = topics[number]["terms"] + common
            clock = START + day * DAY + hour * 3600 + rng.randint(0, 900)
            count = rng.randint(50, 90)
            spots = dict(zip(sorted(rng.sample(range(count), len(held))), held))
            for turn in range(count):
                fact = spots.get(turn)
                stream = rng.choice(["system", "system", "mic"])
                if fact:
                    text = fact["spoken"]
                else:
                    parts = [week.fill(rng.choice(WORK_TALK), terms) for _ in range(rng.choice([1, 1, 2]))]
                    parts += [week.aside() for _ in range(rng.choice([1, 1, 2, 2]))]
                    text = spoken_style(rng, ". ".join(parts))
                clock += week.say(clock, text, stream, echo=0.3) + rng.uniform(0.3, 6)
        for _ in range(60):
            number = rng.choices(range(len(topics)), weights)[0]
            text = week.fill(rng.choice(WORK_TALK), topics[number]["terms"] + common)
            text = spoken_style(rng, text + ". " + week.aside())
            week.say(base + rng.uniform(0, 9 * 3600), text, "mic")
    return week, topics, facts


def visit(week, page, now, captures, spot):
    rng = week.rng
    height = rng.randint(22, 42)
    top = rng.randrange(max(1, len(page["lines"]) - height))
    if spot is not None:
        top = max(0, spot - rng.randint(2, height - 3))
    unread = rng.randint(1, 40)
    for _ in range(captures):
        seconds = rng.randint(15, 80)
        chrome = [name if rng.random() < 0.9 else f"{name} {unread}" for name in page["chrome"]]
        lines = page["lines"][top : top + height]
        extra = [f"Last updated {rng.randint(1, 59)} minutes ago"]
        week.screen(now, seconds, page, [page["title"]] + chrome[: page["shown"]] + lines + extra)
        now += seconds + rng.randint(1, 20)
        unread += rng.choice([0, 1, 1, 3])
        if spot is None and rng.random() < 0.6:
            top = min(max(0, top + rng.randint(-20, 25)), max(0, len(page["lines"]) - height))
    return now + rng.randint(5, 240)


def prose(files=("DECISIONS.md",)):
    text = "\n".join(
        subprocess.run(
            ["git", "show", f"{PROSE}:{name}"], cwd=ROOT, check=True, capture_output=True, text=True
        ).stdout
        for name in files
    )
    if len(files) > 1:
        text = re.sub(r"https?://\S+", "", text)
    text = re.sub(r"\S+@\S+|\S+\.\S+\.\S+|/Users/\S*", "someone", text)
    common = collections.Counter(re.findall(r"\b[a-z]+\b", text))
    names = {name.lower() for name in re.findall(r"\b[A-Z][a-z]+", text) if common[name.lower()] < 10}
    text = re.sub(r"[A-Za-z]+\d*", lambda m: "someone" if m[0].lower() in names else m[0], text)
    sections = []
    for part in re.split(r"^#{2,3} ", text, flags=re.M)[1:]:
        title, _, body = part.partition("\n")
        body = re.sub(r"```.*?```", "", body, flags=re.S)
        body = re.sub(r"[`*|]", "", body)
        if len(body.split()) >= (120 if len(files) == 1 else 60):
            sections.append((re.sub(r"[`*]", "", title)[:70], body))
    return sections


def wrapped(text, width):
    lines, line = [], ""
    for word in text.split():
        if len(line) + len(word) > width:
            lines.append(line)
            line = ""
        line = (line + " " + word).strip()
    return lines + [line]


def held_week(seed, facts_file="home.txt", files=("DECISIONS.md",), inbox=False):
    week = Week(seed)
    rng = week.rng
    topics, facts = bank(facts_file)
    sections = prose(files)
    rng.shuffle(sections)
    readers = {
        "Reader": ["Library", "Highlights", "Appearance", "Table of Contents", "Continue Reading"],
        "Wiki": ["Main page", "Contributions", "Recent changes", "Permanent link", "Page information"],
        "Preview": ["Thumbnails", "Annotate", "Search"],
    }
    pages = []
    for number, (title, body) in enumerate(sections[:120]):
        app = rng.choice(list(readers))
        pages.append(
            {
                "name": f"doc {number}",
                "app": app,
                "title": title,
                "url": f"https://reader.example/{number}" if app == "Wiki" else None,
                "lines": wrapped(body, rng.choice([70, 90, 110])),
                "chrome": readers[app],
            }
        )
    rooms = [
        {
            "name": f"room {topic['name']}",
            "app": "Messages",
            "title": f"Family {topic['name']}",
            "url": None,
            "lines": [],
            "chrome": ["New Message", "Pinned", "Details", "Share location"],
        }
        for topic in topics
    ]
    shell = {"name": "shell", "app": "Terminal", "title": "zsh", "url": None, "lines": [], "chrome": []}
    for index, fact in enumerate(facts):
        fact["mode"] = "screen" if index % 2 == 0 else "audio"
        fact["day"] = rng.randrange(7)
    favourites = rng.sample(pages, 15)
    if inbox:
        for number in range(6):
            mixed = rng.sample(facts, 12)
            words = [word for fact in mixed for word in (fact["near"] + " " + fact["key"]).split()]
            rng.shuffle(words)
            lines = [" ".join(words[at : at + 4]) for at in range(0, len(words), 4)]
            page = {"name": f"inbox {number}", "app": "Mail", "title": "Inbox", "url": None}
            page |= {"lines": lines, "chrome": ["Inbox", "Sent", "Drafts", "Flagged"]}
            pages.append(page)
            favourites.append(page)
    for day in range(7):
        now = START + day * DAY + 8 * 3600
        waiting = [fact for fact in facts if fact["day"] == day and fact["mode"] == "screen"]
        while now < START + day * DAY + 21 * 3600:
            pick = rng.random()
            if pick < 0.5:
                page = rng.choice(favourites if rng.random() < 0.6 else pages)
                height, top = rng.randint(14, 30), 0
                while top < len(page["lines"]) and rng.random() < 0.9:
                    seconds = rng.randint(20, 150)
                    lines = page["chrome"] + [page["title"]] + page["lines"][top : top + height]
                    week.screen(now, seconds, page, lines)
                    now += seconds + 2
                    top += rng.randint(3, height)
            elif pick < 0.8:
                fact = waiting.pop() if waiting else None
                room = rooms[fact["topic"] if fact else rng.randrange(len(rooms))]
                terms = topics[rooms.index(room)]["terms"]
                for turn in range(rng.randint(2, 7)):
                    room["lines"].append(week.fill(rng.choice(HOME_CHAT), terms))
                    if fact and turn == 1:
                        room["lines"].append(fact["shown"])
                    seconds = rng.randint(5, 60)
                    week.screen(now, seconds, room, room["chrome"] + room["lines"][-12:])
                    now += seconds + 2
            else:
                for _ in range(rng.randint(1, 5)):
                    command, output = rng.choice(COMMANDS)
                    shell["lines"] += ["$ " + command, output]
                    seconds = rng.randint(5, 40)
                    week.screen(now, seconds, shell, shell["lines"][-30:])
                    now += seconds + 2
            now += rng.randint(10, 400)
        for hour in [9, 14, 19]:
            clock = START + day * DAY + hour * 3600 + rng.randint(0, 1200)
            talks = [fact for fact in facts if fact["day"] == day and fact["mode"] == "audio"]
            mine = [fact for fact in talks if fact["topic"] % 3 == (hour - 9) // 5]
            body = " ".join(part for _, part in rng.sample(sections, 8))
            words = re.sub(r"[^A-Za-z' .,-]", " ", body).split()
            place = 0
            while place < len(words) and place < 1700:
                size = rng.randint(7, 26)
                clock += week.say(clock, " ".join(words[place : place + size]), "system", echo=0.35) + rng.uniform(0, 2)
                place += size
                if rng.random() < 0.3:
                    topic = rng.choice(topics)
                    text = mine.pop()["spoken"] if mine else week.fill(rng.choice(HOME_TALK), topic["terms"])
                    if rng.random() < 0.4:
                        extra = rng.choice(sections)[1]
                        text += " " + " ".join(re.sub(r"[^A-Za-z' ]", " ", extra).split()[:14])
                    clock += week.say(clock, text, "mic") + rng.uniform(0.2, 3)
            for fact in mine:
                clock += week.say(clock, fact["spoken"], "mic") + 2
    return week, topics, facts


def clues(text, screen):
    if screen:
        text = " ".join(line for line in text.split("\n") if not re.search(r"[0-9@:/#$%=+_]", line))
    words = list(dict.fromkeys(re.findall(r"\b[a-z]+\b", text.lower())[:64]))
    content = [word for word in words if 4 <= len(word) < 16 and word not in STOP]
    if len(words) < 8 or len(content) < 2:
        return None
    longest = sorted(content, key=len, reverse=True)[:2]
    return sorted(longest, key=words.index)


def tokens(text):
    return set(re.findall(r"[a-z0-9]+", text.lower()))


def mistyped(rng, text):
    words = text.split()
    spot = max(range(len(words)), key=lambda index: len(words[index]))
    word = words[spot]
    at = rng.randrange(1, len(word) - 1)
    kind = rng.choice(["swap", "drop", "double", "wrong"])
    if kind == "swap":
        word = word[:at] + word[at + 1] + word[at] + word[at + 2 :]
    elif kind == "drop":
        word = word[:at] + word[at + 1 :]
    elif kind == "double":
        word = word[:at] + word[at] + word[at:]
    else:
        word = word[:at] + rng.choice("aeioulnrst") + word[at + 1 :]
    if word == words[spot]:
        word = word[:-2] + word[-1]
    words[spot] = word
    return " ".join(words)


def questions(style, week, topics, facts, count):
    rng = random.Random(f"questions {style} {len(week.screens)} {len(week.speech)}")
    asked = []

    def add(kind, text, target, same=()):
        asked.append(
            {
                "id": f"q{len(asked):04d}",
                "kind": kind,
                "q": text,
                "target": sorted(set(target)),
                "same": sorted(set(target) | set(same)),
            }
        )

    mic = [row for row in week.speech if row["stream"] == "mic"]
    seen = set()
    for row in rng.sample(mic, len(mic)):
        pair = clues(row["text"], False)
        if not pair or " ".join(pair) in seen:
            continue
        seen.add(" ".join(pair))
        twin = [row["twin"]] if row["twin"] else []
        add("speech one word", pair[0], [row["id"]], twin)
        add("speech two words", " ".join(pair), [row["id"]], twin)
        if len(seen) == count:
            break
    seen = set()
    for row in rng.sample(week.screens, len(week.screens)):
        pair = clues(row["text"], True)
        if not pair or " ".join(pair) in seen:
            continue
        seen.add(" ".join(pair))
        proof = [line for line in row["text"].split("\n") if set(pair) & tokens(line)]
        same = [
            other["id"]
            for other in week.screens
            if other["page"] == row["page"] and all(line in other["text"] for line in proof)
        ]
        add("screen one word", pair[0], [row["id"]], same)
        add("screen two words", " ".join(pair), [row["id"]], same)
        if len(seen) == count:
            break
    for fact in facts:
        if fact["mode"] == "screen":
            target = [row["id"] for row in week.screens if fact["shown"] in row["text"]]
        else:
            planted = [row for row in week.speech if fact["spoken"] in row["text"]]
            target = [row["id"] for row in planted] + [row["twin"] for row in planted if row["twin"]]
        if not target:
            raise SystemExit("fact was never seen: " + fact["shown"])
        where = " " + ("screen" if fact["mode"] == "screen" else "speech")
        add("right words" + where, fact["key"], target)
        add("typo" + where, mistyped(rng, fact["key"]), target)
        add("one wrong word" + where, fact["near"], target)
        add("right words in a question" + where, "what was that about " + fact["key"], target)
        add("other wording" + where, fact["ask"], target)
        for text in fact["rough"]:
            add("short rough idea" + where, text, target)
    everything = [tokens(row["text"] + " " + row.get("title", "")) for row in week.screens + week.speech]
    vocabulary = set().union(*everything)
    for word in NONSENSE:
        if word not in vocabulary:
            add("no answer nonsense", word + " " + rng.choice(NONSENSE), [])
    for text in ABSENT["work" if style == "work" else "held"]:
        add("no answer question", text, [])
    single = [(n, term) for n, topic in enumerate(topics) for term in topic["terms"] if " " not in term]
    pairs = 0
    while pairs < 20:
        (left, one), (right, two) = rng.sample(single, 2)
        if left == right or not {one, two} <= vocabulary or any({one, two} <= words for words in everything):
            continue
        add("no answer never together", f"{one} {two}", [])
        pairs += 1
    return asked


def club_week(seed):
    return held_week(seed, "club.txt", ("README.md", "ARCHITECTURE.md"), inbox=True)


def final_week(seed):
    files = ("docs/FEATURES.md", "docs/meeting-lab.md", "docs/synthetic-workday.md", "ARCHITECTURE.md")
    return held_week(seed, "street.txt", files, inbox=True)


STYLES = {"work": work_week, "held": held_week, "club": club_week, "final": final_week}


def build(style, seed, count=60):
    week, topics, facts = STYLES[style](seed)
    asked = questions(style, week, topics, facts, count)
    return {"style": style, "seed": seed, "screens": week.screens, "speech": week.speech, "questions": asked}


def several(style, seed, weeks):
    parts = [build(style, seed * 100 + number) for number in range(weeks)]
    questions = {}
    for number, part in enumerate(parts):
        rename = lambda name: f"{number}-{name}"
        for row in part["screens"] + part["speech"]:
            row["id"] = rename(row["id"])
            for field in ("at", "until", "end"):
                if field in row:
                    row[field] = round(row[field] + number * 7 * DAY, 3)
        for asked in part["questions"]:
            if asked["kind"] == "no answer never together":
                continue
            kept = questions.setdefault((asked["kind"], asked["q"]), dict(asked, target=[], same=[]))
            for field in ("target", "same"):
                kept[field] += [rename(name) for name in asked[field]]
    for number, asked in enumerate(questions.values()):
        asked["id"] = f"q{number:04d}"
    return {
        "style": style,
        "seed": seed,
        "screens": [row for part in parts for row in part["screens"]],
        "speech": [row for part in parts for row in part["speech"]],
        "questions": list(questions.values()),
    }


if __name__ == "__main__":
    if len(sys.argv) not in (4, 5) or sys.argv[1] not in STYLES:
        raise SystemExit("usage: make_search_week.py work|held|club|final SEED OUTPUT [WEEKS]")
    seed, weeks = int(sys.argv[2]), int(sys.argv[4]) if len(sys.argv) == 5 else 1
    data = build(sys.argv[1], seed) if weeks == 1 else several(sys.argv[1], seed, weeks)
    pathlib.Path(sys.argv[3]).write_text(json.dumps(data, separators=(",", ":"), ensure_ascii=False))
    print(len(data["screens"]), "screens", len(data["speech"]), "speech", len(data["questions"]), "questions")
