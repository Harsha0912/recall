import collections
import datetime
import json
import random
import re

DAY = 86_400
MANY = (10, 300)
WORD = re.compile(r"[a-z0-9]+")
CLOCK = re.compile(r"\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\b|\b\d{1,2}(?::\d\d| ?[ap]m)\b", re.I)
NEAR = collections.defaultdict(str)
for line in ("qwertyuiop", "asdfghjkl", "zxcvbnm"):
    for one, two in zip(line, line[1:]):
        NEAR[one] += two
        NEAR[two] += one
EAR = [("ie", "ei"), ("ei", "ie"), ("ph", "f"), ("ck", "k"), ("ce", "se"), ("ite", "ate"), ("ea", "ee"),
       ("ou", "u"), ("ence", "ance"), ("ance", "ence"), ("tion", "shun"), ("le", "el"), ("er", "or"), ("c", "k")]
COMMON = set("about after again also always another anything because before being could does doing down from have "
             "having here into just more most much only other over really same should some something still such than "
             "that their them then there these they thing this those through under until very want were what when "
             "where which while will with would your the and for was are how who why did had has our his her its "
             "not but all can out get got one two too any".split())
SLIPS = ("missing", "extra", "doubled", "swapped", "neighbour", "first letter", "last letter", "by ear", "run together")
PARTS = {"morning": (5, 12), "afternoon": (12, 17), "evening": (17, 24)}


def words(text):
    return [w for w in WORD.findall(text.lower()) if len(w) > 2 and w not in COMMON]


def plain(piece):
    return piece.isascii() and piece.isalpha() and len(piece) > 3 and piece.lower() not in COMMON


def slip(rng, word, way):
    n = rng.randrange(1, len(word) - 1)
    if way == "missing":
        return word[:n] + word[n + 1 :]
    if way == "extra":
        return word[:n] + rng.choice(NEAR[word[n].lower()] or "e") + word[n:]
    if way == "swapped":
        return word[:n] + word[n + 1] + word[n] + word[n + 2 :]
    if way in ("neighbour", "first letter", "last letter"):
        n = {"first letter": 0, "last letter": len(word) - 1}.get(way, n)
        return word[:n] + rng.choice(NEAR[word[n].lower()] or "e") + word[n + 1 :]
    if way == "by ear":
        found = [(a, b) for a, b in EAR if a in word]
        if found:
            a, b = rng.choice(found)
            return word.replace(a, b, 1)
    return word[:n] + word[n] + word[n:]


def misspelled(rng, text, way):
    pieces = text.split()
    spots = [n for n, piece in enumerate(pieces) if plain(piece)]
    if way == "run together":
        pairs = [n for n in spots if n + 1 in spots]
        if not pairs:
            return None
        n = rng.choice(pairs)
        return " ".join(pieces[:n] + [pieces[n] + pieces[n + 1]] + pieces[n + 2 :])
    if not spots:
        return None
    for n in rng.sample(spots, 2 if len(spots) > 1 and rng.random() < 0.2 else 1):
        pieces[n] = slip(rng, pieces[n], way)
    wrong = " ".join(pieces)
    return None if wrong == text else wrong


def typos(rng, moment, held, number):
    lines = [w for line in moment["screen"] for w in [words(line)] if len(w) >= 2]
    said = [w for turn in moment["speech"] for w in [words(turn["text"])] if len(w) >= 3]
    speech = bool(said) and number % 6 == 0
    shape = ("words", "words", "one word", "question")[number % 4]
    asked = [q for q in moment["questions"] if q["kind"] in ("words", "detail", "asked seen") and "screen" in q["needs"]]
    for _ in range(50):
        base = rng.choice(said if speech else lines)
        if shape == "question" and asked and not speech:
            text = rng.choice(asked)["q"]
        elif shape == "one word":
            text = min(base, key=lambda w: (held[w], -len(w)))
        else:
            start = rng.randrange(max(1, len(base) - 1))
            text = " ".join(base[start : start + rng.randint(2, 3)])
        way = rng.choice(SLIPS)
        wrong = misspelled(rng, text, way)
        if wrong:
            new = sorted(set(words(wrong)) - set(words(text)))
            trap = "the wrong word exists too" if any(w in held for w in new) else None
            plant = new[0] if new and not trap and rng.random() < 0.25 else None
            return {"kind": "hard typo", "q": wrong, "meant": text, "way": way, "shape": shape, "plant": plant,
                    "trap": "the wrong word exists too" if plant else trap, "needs": ["speech" if speech else "screen"]}
    return None


def clock(stamp):
    return datetime.datetime.fromtimestamp(stamp, datetime.timezone.utc)


def hour(stamp):
    return clock(stamp).hour + clock(stamp).minute / 60


def midnight(stamp):
    return stamp - stamp % DAY


def times(rng, moment, at, spans, now, number):
    today, day = midnight(now), midnight(at)
    gone = round((today - day) / DAY)
    date = clock(at)
    part = next(name for name, (a, b) in PARTS.items() if hour(at) < b)

    def span(a, b):
        return day + a * 3_600, day + b * 3_600

    ways = []
    if gone == 1:
        ways += [("yesterday", span(0, 24)), (f"yesterday {part}", span(*PARTS[part]))]
    if gone == 2:
        ways += [("two days ago", span(0, 24))]
    if 2 <= gone <= 7:
        ways += [(f"last {date:%A}", span(0, 24)), (f"{date:%A} {part}", span(*PARTS[part]))]
    if 7 <= gone <= 13:
        ways += [("last week", (today - 13 * DAY, today - 6 * DAY))]
    if gone > 7:
        ways += [(f"on {date:%B} {date.day}", span(0, 24)), (f"{date:%b} {date.day} {part}", span(*PARTS[part]))]
    if date.month == clock(now - clock(now).day * DAY).month:
        first = day - (date.day - 1) * DAY
        ways += [("last month", (first, first + 31 * DAY))]
    text, (left, right) = rng.choice(ways)
    trap = None
    if gone <= 7 and rng.random() < 0.4:
        near = round(hour(at) + rng.uniform(-0.7, 0.7))
        text = re.sub(r" (morning|afternoon|evening)$", "", text) + f" around {(near - 1) % 12 + 1}"
        left, right, trap = at - 5_400, at + 5_400, "a bit off"
    elif gone in (1, 2) and rng.random() < 0.25:
        text, trap = ("two days ago" if gone == 1 else "yesterday"), "wrong day"
        left, right = span(0, 24)
    asked = [q for q in moment["questions"] if q["kind"] in ("vague", "detail", "asked seen") and "screen" in q["needs"]]
    asked = [q for q in asked if not CLOCK.search(q["q"]) and not re.search(r"when|what time|what day|november|december", q["q"], re.I)]
    subject = " ".join(words(moment["title"])[:3])
    q = f"{subject} {text}" if number % 2 or not asked else rng.choice(asked)["q"].rstrip("?. ") + " " + text
    good = [s for s in spans if s[1] >= left and s[0] <= right]
    return {"kind": "hard time", "q": q, "trap": trap, "needs": ["screen"], "right": good or spans[:1]}


def only_time(rng, now):
    gone = rng.randint(1, 6)
    day = midnight(now) - gone * DAY
    part = rng.choice(["morning", "afternoon"])
    name = "yesterday" if gone == 1 else f"{clock(day):%A}"
    left, right = (day + h * 3_600 for h in PARTS[part])
    return {"kind": "hard time", "q": f"what was I doing {name} {part}", "trap": "only a time", "needs": ["screen"],
            "right": [(left, right)]}


def in_text(rng, moment):
    lines = [line for line in moment["screen"] if CLOCK.search(line)]
    if not lines:
        return None
    line = rng.choice(lines)
    found = CLOCK.search(line)
    close = words(line[: found.start()])[-2:] or words(line[found.end() :])[:2]
    if not close:
        return None
    return {"kind": "hard time", "q": " ".join(close + [found[0]]), "trap": "part of the text", "needs": ["screen"]}


def exact(rng, at, own, by_word, by_row, rows, number):
    found = sorted({w for n in own for w in by_row[n] if w in by_word and w not in COMMON and len(w) > 2})
    for _ in range(600):
        pick = rng.sample(found, min(len(found), rng.choice([1, 2, 2, 3, 3])))
        hits = set.intersection(*(by_word[w] for w in pick)) if pick else set()
        if not hits & own or not MANY[0] <= len(hits - own) <= MANY[1]:
            continue
        text = " ".join(pick)
        shape = "{}" if number % 3 else rng.choice(["where did I see {}", "find the page with {}", "that thing with {}"])
        same = sorted(rows[n][0] for n in hits if midnight(rows[n][0]) == midnight(at))
        return {"kind": "hard exact", "q": shape.format(text), "trap": None if number % 3 else "in a sentence",
                "needs": ["screen"], "others": len(hits - own), "right": [(t, t) for t in same],
                "also": sorted(rows[n][0] for n in hits)}
    return None


def ask(history, key, moments, seed, now):
    rng = random.Random(f"hard {seed}")
    places = {row["m"]: (row["from"], row["to"], row["also"]) for row in key}
    want = {w for m in moments for line in m["screen"] + [m["title"]] for w in words(line)}
    rows, by_word, by_row, held = [], collections.defaultdict(set), {}, collections.Counter()
    own = collections.defaultdict(set)
    with open(history, encoding="utf-8") as file:
        for n, line in enumerate(file):
            row = json.loads(line)
            rows.append((row["at"], row["t"], row["m"]))
            found = set(WORD.findall((row["text"] + " " + (row.get("title") or "")).lower()))
            held.update(found)
            if row["t"] == "s":
                for w in found & want:
                    by_word[w].add(n)
                if row["m"]:
                    own[row["m"]].add(n)
                    by_row[n] = found
    made = []
    for number, moment in enumerate(moments):
        at, end, also = places[moment["id"]]
        spans = [(at, end)] + [(t, t + 30) for t in also]
        timed = in_text(rng, moment) if number % 6 == 0 else only_time(rng, now) if number % 12 == 1 else None
        for found in (
            typos(rng, moment, held, number),
            timed or times(rng, moment, at, spans, now, number),
            exact(rng, at, own[moment["id"]], by_word, by_row, rows, number),
        ):
            if found:
                common = {"id": f"{moment['id']}-h{found['kind'][5:7]}", "m": moment["id"], "from": at, "to": end}
                made.append(common | {"answer": moment["title"], "accept": [], "also": also, "extra": True, "now": now} | found)
    plants = {}
    free = [n for n, row in enumerate(rows) if row[1] == "s" and not row[2]]
    for question in made:
        if question.get("plant"):
            for n in rng.sample(free, rng.randint(1, 6)):
                plants[n] = question["plant"]
    return made, plants


def plant(history, plants):
    lines = open(history, encoding="utf-8").read().splitlines()
    for n, word in plants.items():
        row = json.loads(lines[n])
        row["text"] += "\n" + word
        lines[n] = json.dumps(row, ensure_ascii=False, separators=(",", ":"))
    with open(history, "w", encoding="utf-8") as file:
        file.write("\n".join(lines) + "\n")
