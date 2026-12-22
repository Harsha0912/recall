import random

DAY = 86_400
HEADS = "bra kel mor tav lin dor fen gri hal jos pel quen ros sel tur ver wim yar zan cor".split()
TAILS = "dock mere wick ano ella iston ovar una ett isk ombe ade ury elle arn eko ish olt amor inda".split()
PLAIN = ("regatta kiln trellis gazebo ledgerstone sextant plinth tombola marquee lathe pergola turntable "
         "mandolin zeppelin decanter gyroscope abacus toboggan palisade harpsichord").split()
SAID = ["yeah {n} said the same", "can you ask {n}", "that was before {n}", "sorry, {n} again", "{n}, I think",
        "not {n}, the other one", "we can do {n} after lunch", "hang on, {n} is calling", "is that {n} or not",
        "I sent it to {n} already", "{n} will know", "leave {n} out of it for now", "okay so {n} first"]
PASSING = ["{n}", "Recent: {n}", "Also mentioned: {n}", "cc {n}", "See also {n}", "{n} and 4 others"]
PAGE = ["{n} overview", "What changed in {n} since the last version", "{n} is owned by the {x} team",
        "Open questions about {n}", "Decision: keep {n} as it is until the {x} review", "{n} costs {d} a month",
        "Next steps for {n}: {x}, then {y}", "Risks: {n} depends on the {x}", "Contact for {n} is on the {y} page",
        "Notes from the {n} visit on the {x}", "{n} was moved to the {y} folder"]
CHAT = ["{w}: did you see what {n} sent about the {x}", "me: yes, {n} wants it by {d}", "{w}: {n} is fine with the {y}",
        "me: I will tell {n} about the {x}", "{w}: {n} asked for {d} copies", "me: ok, so {n} goes with the {y}",
        "{w}: anything else for {n}?", "me: only the {x}"]
OLDER = ["{n} from {age}", "the {n} page {age}", "what did I read about {n} {age}"]
HEARD = ["what did they say about {n}", "who talked about {n}"]


def names(rng, count):
    made = sorted({head + tail for head in HEADS for tail in TAILS})
    return rng.sample(made, count - count // 4) + rng.sample(PLAIN, count // 4)


def age(at, now):
    gone = round((now - now % DAY - (at - at % DAY)) / DAY)
    return "yesterday" if gone == 1 else f"{gone} days ago" if gone < 7 else "last week" if gone < 14 else f"{round(gone / 7)} weeks ago"


class Names:
    def __init__(self, seed, days, count, start, now, clear, around, background):
        self.rng = random.Random(f"names {seed} {days}")
        self.start, self.now, self.clear, self.around = start, now, clear, around
        self.background = background
        self.days = days
        self.rows, self.key = [], []
        for number, name in enumerate(names(self.rng, count)):
            self.add(number, name)

    def when(self, first, last):
        for _ in range(2_000):
            at = self.rng.uniform(first, last)
            if (at - self.start) % DAY < 11 * 3_600 - 400 and self.clear(at) and self.clear(at + 200):
                return at
        raise SystemExit("no free time for a name")

    def said(self, name, at):
        text = self.rng.choice(SAID).format(n=name)
        stream = self.rng.choice(["mic", "system"])
        who = "me" if stream == "mic" else f"speaker {self.rng.randint(2, 4)}"
        self.rows.append({"t": "a", "at": round(at, 3), "until": round(at + 2.5, 3), "stream": stream, "who": who, "text": text, "m": None})

    def about(self, name, number, visit, at):
        rng = self.rng
        chat = rng.random() < 0.5
        details = ["lantern", "bridge", "saddle", "harvest", "whistle", "orchard", "anchor", "canvas", "glacier", "basket"]
        fill = lambda line: line.format(n=name.title(), x=rng.choice(details), y=rng.choice(details), d=rng.randint(12, 980), w=self.friend)
        lines = [fill(rng.choice(CHAT if chat else PAGE)) for _ in range(rng.randint(6, 14))]
        terms = rng.choice(self.background.topics)["terms"]
        lines += [self.background.line(terms) for _ in range(rng.randint(5, 30))]
        rng.shuffle(lines)
        title = f"{name.title()} and {self.friend}" if chat else f"{name.title()} {rng.choice(['notes', 'plan', 'overview', 'brief'])}"
        app = "Messages" if chat else rng.choice(["Safari", "Notes", "Preview"])
        times = []
        for _ in range(rng.randint(1, 3)):
            shown = [title] + lines[: rng.randint(max(6, len(lines) - 4), len(lines))]
            self.rows.append({"t": "s", "at": round(at, 3), "until": round(at + 40, 3), "app": app, "title": title,
                              "url": None if chat else f"https://names.example.com/{number}/{visit}", "text": "\n".join(self.around(at, app, shown)), "m": None})
            times.append(round(at, 3))
            at += 45
        return times

    def passing(self, name, at):
        page = self.rng.choice(self.background.pages)
        lines = self.background.view(page)
        lines.insert(self.rng.randint(3, len(lines)), self.rng.choice(PASSING).format(n=name.title()))
        self.rows.append({"t": "s", "at": round(at, 3), "until": round(at + 10, 3), "app": page["app"], "title": page["title"],
                          "url": page["url"], "text": "\n".join(self.around(at, page["app"], lines)), "m": None})

    def add(self, number, name):
        rng, now = self.rng, self.now
        self.friend = rng.choice(["Ottilie", "Bram", "Sunniva", "Caspian", "Ingrith", "Leopold"])
        fresh = ("last hour", "today", "days ago", "last hour", "today", "only old")[number % 6]
        latest = {"last hour": (now - 3_500, now - 300), "today": (now - 10 * 3_600, now - 3_700),
                  "days ago": (now - 4 * DAY, now - DAY), "only old": (now - 15 * DAY, now - 8 * DAY)}[fresh]
        last = self.when(*latest)
        pages = [self.about(name, number, 0, last)]
        for visit in range(1, rng.randint(2, 4)):
            pages.append(self.about(name, number, visit, self.when(self.start, last - DAY)))
        for _ in range(rng.randint(12, 45)):
            self.said(name, self.when(self.start, now - 60))
        for _ in range(rng.randint(1, 3)):
            self.said(name, self.when(max(last + 100, now - 2 * DAY), now - 30) if last + 200 < now else self.when(now - 2 * DAY, now - 30))
        for _ in range(rng.randint(3, 12)):
            self.passing(name, self.when(self.start, now - 60))
        base = {"m": f"n{number:02}", "answer": name.title(), "accept": [], "needs": ["screen"], "extra": True, "now": now}
        base |= {"also": sorted(t for page in pages for t in page), "fresh": fresh}
        span = lambda page: {"from": page[0], "to": page[-1], "right": [[page[0], page[-1]]]}
        self.key.append(base | span(pages[0]) | {"id": f"n{number:02}-one", "kind": "one word", "q": name if number % 2 else name.title()})
        old = [page for page in pages[1:] if round(now - page[0]) > 2 * DAY]
        if old:
            page = rng.choice(old)
            text = rng.choice(OLDER).format(n=name, age=age(page[0], now))
            same = [[p[0], p[-1]] for p in pages if age(p[0], now) == age(page[0], now)]
            self.key.append(base | span(page) | {"id": f"n{number:02}-old", "kind": "one word, older on purpose", "q": text, "right": same})
        if number % 3 == 0:
            talk = self.when(self.start, now - DAY)
            for turn, line in enumerate((f"so about {name}, they moved the whole thing to the spring", f"right, and {name} still needs the budget signed off",
                                         f"I told them {name} is the one holding it up, honestly", f"fine, let us pick {name} up again on the next call")):
                stream = "mic" if turn % 2 else "system"
                self.rows.append({"t": "a", "at": round(talk + turn * 7, 3), "until": round(talk + turn * 7 + 6, 3), "stream": stream,
                                  "who": "me" if turn % 2 else "speaker 2", "text": line, "m": None})
            self.key.append(base | {"id": f"n{number:02}-heard", "kind": "one word, asked for speech", "needs": ["speech"], "also": [],
                                    "from": talk, "to": talk + 27, "right": [[talk, talk + 27]], "q": rng.choice(HEARD).format(n=name)})
