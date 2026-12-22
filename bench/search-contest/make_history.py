import datetime
import json
import pathlib
import random
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import make_search_week as week

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import crowd
import hard
import single

END = 1_797_800_400
MORNING = 1_797_757_200
DAY = 86_400
HOURS = 11 * 3600
QUIET = 90
SCREENS = 1_200
SPEECH = 600
LONGEST = 40
SMALL = set(week.STOP) | {"about", "would", "could", "there", "where", "which", "their", "after"}


def load(folder):
    moments = []
    for path in sorted(pathlib.Path(folder).glob("part-*.jsonl")):
        moments += [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
    talks = {}
    for path in sorted(pathlib.Path(folder).glob("talk-*.jsonl")):
        for line in path.read_text().splitlines():
            row = json.loads(line)
            talks[row["id"]] = row
    for moment in moments:
        if moment["id"] in talks:
            moment["speech"] = heard(talks[moment["id"]]["speech"])
            moment["questions"] = moment["questions"] + talks[moment["id"]]["questions"]
    return moments


def heard(turns):
    cut = []
    for turn in turns:
        line = []
        for sentence in re.split(r"(?<=[.?!]) ", turn["text"]):
            words = sentence.split()
            if line and len(line) + len(words) > LONGEST:
                cut.append(turn | {"text": " ".join(line)})
                line = []
            line += words
            while len(line) > LONGEST:
                cut.append(turn | {"text": " ".join(line[:LONGEST])})
                line = line[LONGEST:]
        if line:
            cut.append(turn | {"text": " ".join(line)})
    return cut


class Background:
    def __init__(self, rng, moments):
        self.rng = rng
        self.topics = [
            topic
            for name in ("work.txt", "home.txt", "club.txt", "street.txt")
            for topic in week.bank(name)[0]
        ]
        self.lines = week.WORK_LINES + week.HOME_CHAT
        self.talk = week.WORK_TALK + week.HOME_TALK
        self.apps = sorted({moment["app"] for moment in moments})
        self.words = []
        for moment in moments:
            text = " ".join(moment["screen"] + [turn["text"] for turn in moment["speech"]])
            found = {w for w in re.findall(r"[A-Za-z]{4,}", text) if w.lower() not in SMALL}
            if len(found) > 5:
                self.words.append(sorted(found))
        self.pages = [self.page(number) for number in range(300)]

    def fill(self, template, terms):
        a, b = self.rng.sample(terms, 2)
        return template.format(a=a, b=b)

    def echo(self):
        one, two = self.rng.sample(self.words, 2)
        rng = self.rng
        if rng.random() < 0.5:
            two = one
        return self.fill(rng.choice(self.lines + self.talk), [rng.choice(one), rng.choice(two)])

    def line(self, terms):
        rng, pick = self.rng, self.rng.random()
        if pick < 0.06:
            return self.echo()
        if pick < 0.45:
            return self.fill(rng.choice(self.lines), terms)
        first, second = rng.sample(week.DETAILS, 2)
        return rng.choice(week.ASIDES).format(x=first, y=second)

    def page(self, number):
        rng = self.rng
        topic = rng.choice(self.topics)
        app = rng.choice(self.apps)
        chrome = rng.choice(list(week.WORK_APPS.values())).split(",")
        name = f"{topic['name']} {rng.choice(topic['terms'])} {number}".title()
        return {
            "app": app,
            "title": f"{name} - {app}",
            "url": f"https://pages.example.com/{number}" if rng.random() < 0.6 else None,
            "chrome": rng.sample(chrome, 9),
            "lines": [self.line(topic["terms"]) for _ in range(rng.randint(40, 160))],
        }

    def turnover(self):
        for _ in range(45):
            spot = self.rng.randrange(len(self.pages))
            self.pages[spot] = self.page(self.rng.randrange(1_000_000))

    def view(self, page):
        height = self.rng.randint(22, 48)
        top = self.rng.randrange(max(1, len(page["lines"]) - height))
        return [page["title"]] + page["chrome"] + page["lines"][top : top + height]

    def said(self):
        rng = self.rng
        terms = rng.choice(self.topics)["terms"]
        parts = [self.fill(rng.choice(self.talk), terms)]
        if rng.random() < 0.08:
            parts.append(self.echo())
        if rng.random() < 0.6:
            first, second = rng.sample(week.DETAILS, 2)
            parts.append(rng.choice(week.ASIDES).format(x=first, y=second))
        return week.spoken_style(rng, ". ".join(parts))


def screen(at, until, app, title, url, lines, moment=None):
    row = {"t": "s", "at": round(at, 3), "until": round(until, 3), "app": app, "title": title}
    return row | {"url": url, "text": "\n".join(lines), "m": moment}


def speech(at, seconds, stream, who, text, moment=None):
    row = {"t": "a", "at": round(at, 3), "until": round(at + seconds, 3), "stream": stream}
    return row | {"who": who, "text": text, "m": moment}


def placed(rng, days, moments):
    spots = [(day, slot) for day in range(3, days - 1) for slot in range(5)]
    chosen = rng.sample(spots, len(moments))
    start = END - days * DAY
    return [start + day * DAY + slot * 7_200 + rng.randint(600, 6_000) for day, slot in chosen]


def show(rng, background, moment, at):
    terms = rng.choice(background.topics)["terms"]
    long = rng.random() < 0.5
    before = [background.line(terms) for _ in range(rng.randint(5, 25) if long else 0)]
    after = [background.line(terms) for _ in range(rng.randint(5, 25) if long else 0)]
    names = next(iter(rng.sample(list(week.WORK_APPS.values()), 1))).split(",")
    head = [moment["title"]] + rng.sample(names, 5)
    rows, clock = [], at
    for turn in range(rng.randint(1, 3)):
        stay = rng.randint(20, 50)
        skip = rng.randint(0, 3) if turn else 0
        lines = head + before[skip:] + moment["screen"] + after
        rows.append(
            screen(clock, clock + stay, moment["app"], moment["title"], moment["url"], lines, moment["id"])
        )
        clock += stay + 1
    talk = at + 4
    for turn in moment["speech"]:
        seconds = max(1.5, len(turn["text"].split()) * 0.38)
        stream = "mic" if turn["who"].lower() == "me" else "system"
        who = "me" if stream == "mic" else turn["who"]
        rows.append(speech(talk, seconds, stream, who, turn["text"], moment["id"]))
        talk += seconds + rng.uniform(0.3, 2)
    return rows, max(clock, talk)


def dated(rng, moment, at):
    asked = [
        question
        for kind in ("vague", "detail", "other words", "words", "changed", "wrong detail", "typo")
        for question in moment["questions"]
        if question["kind"] == kind
    ]
    day = datetime.datetime.fromtimestamp(at, datetime.timezone.utc)
    part = "morning" if day.hour < 12 else "afternoon" if day.hour < 17 else "evening"
    when = rng.choice(
        [f"on {day:%B} {day.day}", f"on {day:%A} {day:%B} {day.day}", f"the {part} of {day:%B} {day.day}"]
    )
    question = asked[0]
    return question | {"kind": "with a time", "q": question["q"].rstrip("?. ") + " " + when}


def two(text):
    found = [w for w in re.findall(r"[a-z]+", text.lower()) if len(w) > 3 and w not in SMALL]
    found = list(dict.fromkeys(found))
    if len(found) < 2:
        return None
    longest = sorted(found, key=len, reverse=True)[:2]
    return sorted(longest, key=found.index)


def paired(rng, moment):
    said = [turn["text"] for turn in moment["speech"] if two(turn["text"])]
    shown = [line for line in moment["screen"] if two(line)]
    if not said or not shown:
        return []
    asked = []
    for place, needs, lines in (("said", "speech", said), ("shown", "screen", shown)):
        words = " ".join(two(rng.choice(lines)))
        for kind, text in (("two words", words), ("two words typo", week.mistyped(rng, words))):
            asked.append(
                {"kind": f"{kind} {place}", "q": text, "answer": text, "accept": [], "needs": [needs]}
                | {"extra": True}
            )
    return asked


def like(rng, background, moment, at, days, windows):
    rows = []
    changed = any(question["kind"] == "changed" for question in moment["questions"])
    first = END - days * DAY
    for row in moment["lookalikes"]:
        while True:
            when = at + rng.uniform(-40, 0 if changed else 40) * DAY
            if when < first:
                when = rng.uniform(first, at - 1)
            clear = all(when + 40 < left or when > right for left, right in windows)
            if clear and abs(when - at) > 3_600 and first <= when < END - DAY:
                break
        if row["where"] == "speech":
            stream = rng.choice(["mic", "system"])
            who = "me" if stream == "mic" else f"speaker {rng.randint(2, 4)}"
            rows.append(speech(when, 6, stream, who, row["text"]))
        else:
            page = rng.choice(background.pages)
            lines = background.view(page)
            lines.insert(rng.randint(8, len(lines)), row["text"])
            rows.append(screen(when, when + 30, page["app"], page["title"], page["url"], lines))
    return rows


def build(folder, days, seed, output, answers, busy_life=None, alone_seed=None):
    global END
    if busy_life is not None:
        END = MORNING
    rng = random.Random(f"{seed} {days}")
    moments = load(folder)
    background = Background(rng, moments)
    fixed, windows, key = [], [], []
    shown = []
    for moment, at in zip(moments, placed(rng, days, moments)):
        rows, end = show(rng, background, moment, at)
        fixed += rows
        shown.append((moment, at))
        windows.append((at - QUIET, end + QUIET))
        extra = paired(random.Random(f"{seed} {moment['id']}"), moment)
        for number, question in enumerate(moment["questions"] + [dated(rng, moment, at)] + extra):
            row = {"id": f"{moment['id']}-{number}", "m": moment["id"], "from": at, "to": end}
            key.append(row | question)
    for moment, at in shown:
        fixed += like(rng, background, moment, at, days, windows)
    life = crowd.Crowd(seed, days, busy_life, background, shown, fixed, windows) if busy_life is not None else None
    if life:
        fixed += life.returns()
        for row in key:
            row["also"] = life.also[row["m"]]
        now = END - DAY + HOURS + 60
        alone = single.Names(alone_seed or seed, days, life.knobs["names"], END - days * DAY, now, life.clear, life.around, background)
        if life.knobs["longer"]:
            alone.longer()
        fixed += alone.rows
    fixed.sort(key=lambda row: row["at"])
    windows.sort()
    screens = life.knobs["screens"] if life else SCREENS
    talk = life.knobs["speech"] if life else SPEECH
    counts = {"s": 0, "a": 0}
    with open(output, "w", encoding="utf-8") as file:
        spot = 0
        for day in range(days):
            background.turnover()
            start = END - (days - day) * DAY
            stop = start + DAY
            busy = [window for window in windows if window[1] > start and window[0] < stop]
            rows = []
            while spot < len(fixed) and fixed[spot]["at"] < stop:
                rows.append(fixed[spot])
                spot += 1
            step = HOURS / screens
            favourites = rng.sample(background.pages, 25)
            for number in range(screens):
                at = start + number * step
                if any(left < at + step and at < right for left, right in busy):
                    continue
                page = rng.choice(favourites if rng.random() < 0.6 else background.pages)
                lines = background.view(page)
                if life:
                    lines = life.around(at, page["app"], lines)
                rows.append(
                    screen(at, at + step * 0.8, page["app"], page["title"], page["url"], lines)
                )
            step = HOURS / talk
            for number in range(talk):
                at = start + number * step + rng.uniform(0, step / 2)
                if any(left < at + 15 and at < right for left, right in busy):
                    continue
                stream = rng.choice(["mic", "system", "system"])
                who = "me" if stream == "mic" else f"speaker {rng.randint(2, 4)}"
                rows.append(speech(at, 8, stream, who, background.said()))
            for row in sorted(rows, key=lambda row: row["at"]):
                counts[row["t"]] += 1
                file.write(json.dumps(row, ensure_ascii=False, separators=(",", ":")) + "\n")
    if life:
        asked, plants = hard.ask(output, key, moments, seed, END - DAY + HOURS + 60)
        hard.plant(output, plants)
        key += asked + alone.key
    key.sort(key=lambda row: row["id"])
    pathlib.Path(answers).write_text(json.dumps(key, ensure_ascii=False))
    print("HISTORY days", days, "screens", counts["s"], "speech", counts["a"], "questions", len(key))


if __name__ == "__main__":
    build(sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5], crowd.LIVES[sys.argv[6]] if len(sys.argv) > 6 else None, *sys.argv[7:8])
