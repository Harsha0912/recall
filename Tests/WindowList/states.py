import collections, json, sys

MARKS = ("Private Browsing", "Incognito", "InPrivate", "(Private)")
WORDS = ("parlogrive", "gravendile", "folmarant", "bolandrique", "wexlanther", "hesperdune")
samples = []
for line in open(sys.argv[1]):
    try:
        samples.append(json.loads(line))
    except ValueError:
        print("CUT LINE")
private, sizes, states, missing = set(), {}, {}, 0
for number, sample in enumerate(samples):
    if any(w["onScreen"] and w["publicAllSpaces"] != "yes" and w["width"] >= 100 and w["height"] >= 100 and 0 <= w["layer"] <= 3 for w in sample["windows"]):
        missing += 1
    for w in sample["windows"]:
        if w["width"] < 100 or w["height"] < 100 or not 0 <= w["layer"] <= 3:
            continue
        key, name = (w["pid"], w["id"]), w["title"] + " " + w["accessibilityTitle"]
        if any(mark in name for mark in MARKS + WORDS):
            private.add(key)
        sizes[key] = f"{w['width']}x{w['height']}"
        state = ("on" if w["onScreen"] else "off", "titled" if w["title"] else "untitled", f"ax {w['accessibilityLists']}", f"list {w['publicAllSpaces']}", f"spaces {w['spaces']}", f"ordered {w['orderedIn']}")
        states.setdefault(key, []).append((number, state))
print("SAMPLES", len(samples), "WITH A SCREEN WINDOW MISSING FROM THE LIST", missing)
for key, seen in sorted(states.items()):
    count, longest, run, before = collections.Counter(), collections.Counter(), 0, None
    for number, state in seen:
        run = run + 1 if before == (number - 1, state) else 1
        before = (number, state)
        count[state] += 1
        longest[state] = max(longest[state], run)
    print("WINDOW", *key, "PRIVATE" if key in private else "OTHER", sizes[key], "first", ", ".join(seen[0][1]))
    for state, n in count.most_common():
        print("   ", n, "longest", longest[state], "|", ", ".join(state))
