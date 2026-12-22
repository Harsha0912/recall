import bisect
import random
import re

import make_search_week as week

DAY = 86_400
RETURNS = (0, 0, 1, 1, 2, 3, 5, 8)
KNOBS = {"returns": 1.0, "side": 0.3, "entries": 8, "menus": 24, "reach": 10, "preview": 0.6}
KNOBS |= {"screens": 2_500, "speech": 800, "names": 48, "longer": 0}
LIVES = {
    "busy1": {},
    "longer1": {"longer": 1},
    "busy2": {"side": 0.12, "entries": 6},
    "busy3": {"side": 0.5, "entries": 12, "returns": 2.0},
}


class Crowd:
    def __init__(self, seed, days, knobs, background, shown, fixed, windows):
        self.rng = random.Random(f"crowd {seed} {days}")
        self.knobs = KNOBS | knobs
        self.background = background
        self.windows = sorted(windows)
        self.first = min(at for _, at in shown) - 3 * DAY
        self.last = max(at for _, at in shown) + DAY
        self.shown = sorted(shown, key=lambda pair: pair[1])
        self.times = [at for _, at in self.shown]
        self.also = {moment["id"]: [] for moment, _ in shown}
        self.menus = {}
        for row in fixed:
            if row["t"] == "s" and row["m"]:
                row["text"] = "\n".join(self.around(row["at"], row["app"], row["text"].split("\n"), row["m"]))

    def menu(self, app):
        if app not in self.menus:
            names = sorted({name for names in week.WORK_APPS.values() for name in names.split(",")})
            self.menus[app] = random.Random(f"menu {app}").sample(names, min(len(names), self.knobs["menus"]))
        return self.menus[app]

    def aside(self, at, own):
        rng = self.rng
        left = bisect.bisect_left(self.times, at - self.knobs["reach"] * DAY)
        right = bisect.bisect_right(self.times, at)
        near = [moment for moment, _ in self.shown[left:right] if moment["id"] != own]
        lines = []
        for _ in range(self.knobs["entries"]):
            if near and rng.random() < 0.5:
                moment = rng.choice(near)
                lines.append(moment["title"])
                if rng.random() < self.knobs["preview"]:
                    lines.append(self.cut(rng.choice(moment["screen"])))
            else:
                page = rng.choice(self.background.pages)
                lines.append(page["title"])
                if rng.random() < self.knobs["preview"]:
                    lines.append(self.cut(rng.choice(page["lines"])))
        return lines

    def cut(self, line):
        words = line.split()
        return line if len(words) <= 9 else " ".join(words[:9]) + "…"

    def around(self, at, app, lines, own=None):
        side = self.aside(at, own) if self.rng.random() < self.knobs["side"] else []
        return lines[:1] + self.menu(app) + side + lines[1:]

    def clear(self, at):
        return all(at + 60 < left or at > right for left, right in self.windows)

    def changed(self, lines):
        rng = self.rng
        lines = list(lines)
        for _ in range(rng.randint(1, 3)):
            spot = rng.randrange(len(lines))
            if rng.random() < 0.5 and re.search(r"\d", lines[spot]):
                lines[spot] = re.sub(r"\d", lambda _: str(rng.randint(0, 9)), lines[spot], count=1)
            else:
                lines[spot] = self.background.line(rng.choice(self.background.topics)["terms"])
        if rng.random() < 0.5:
            keep = rng.uniform(0.4, 0.9)
            lines = [line for line in lines if rng.random() < keep] or lines[:1]
        return lines

    def returns(self):
        rng, rows = self.rng, []
        for moment, at in self.shown:
            for _ in range(round(rng.choice(RETURNS) * self.knobs["returns"])):
                for _ in range(200):
                    when = at + rng.choice([-1, 1, 1]) * rng.expovariate(1 / (3 * DAY))
                    if self.first <= when <= self.last and abs(when - at) > 600 and self.clear(when):
                        break
                else:
                    continue
                lines = [moment["title"]] + self.changed(moment["screen"])
                lines = self.around(when, moment["app"], lines, moment["id"])
                rows.append(
                    {"t": "s", "at": round(when, 3), "until": round(when + 30, 3), "app": moment["app"]}
                    | {"title": moment["title"], "url": moment["url"], "text": "\n".join(lines), "m": None}
                )
                self.also[moment["id"]].append(round(when, 3))
        return rows
