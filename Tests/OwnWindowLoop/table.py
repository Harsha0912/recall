import re

NEAR = 7.0


def plain(text):
    return re.sub(r"[^a-z0-9]+", " ", text.lower()).strip()


def words(shot):
    return plain(" ".join(shot.get("text") or []))


def shows(step, shot, steps):
    away = shot.get("away") or {}
    mine = away.get(step["name"], -1)
    if mine < 0 or mine > NEAR or shot["bright"] < 40:
        return False
    if step.get("query"):
        seen = words(shot)
        if plain(step["query"]) not in seen:
            return False
        longer = [s["query"] for s in steps if s.get("query") and s["query"] != step["query"] and s["query"].startswith(step["query"])]
        if any(plain(q) in seen for q in longer):
            return False
    rivals = [away[s["name"]] for s in steps if s["name"] in away and s.get("kind") != step.get("kind")]
    return all(mine <= other for other in rivals)


def judge(scene, shots, moments):
    steps = scene["steps"]
    rows = []
    for step in steps:
        if step["kind"] == "behind":
            continue
        inside = [s for s in shots if step["began"] <= s["at"] <= step["ended"] + 0.3]
        right = [s for s in inside if shows(step, s, steps)]
        black = [s for s in inside if s["bright"] < 40]
        behind = [s for s in inside if s not in right and s not in black and nearest(s, steps) == "behind"]
        late = [s for s in shots if s["at"] > step["ended"] + 0.6 and shows(step, s, steps)]
        cursor = [c for s in right for c in [(s.get("cursor") or {}).get(step["name"])] if c and c[2] > 2]
        saved = [m for m in moments if m["began"] <= step["ended"] and m["ended"] >= step["began"]]
        if step.get("query"):
            text = any("Search: " + step["query"] in m["text"].split("\n") for m in saved)
        else:
            text = any(step.get("title", "") in m["title"] for m in saved)
        rows.append({
            "step": step["name"], "open": round(step["ended"] - step["began"], 1), "picture": bool(right),
            "after": round(min(s["at"] for s in right) - step["began"], 1) if right else None,
            "pictures": len(inside), "right": len(right), "black": len(black), "behind": len(behind),
            "cursor": f"{sum(c[0] + 1 < c[1] for c in cursor)}/{len(cursor)}" if cursor else "-",
            "text": text, "wrongTime": 0 if step.get("repeats") else len(late),
        })
    return rows


def nearest(shot, steps):
    away = {n: v for n, v in (shot.get("away") or {}).items() if v >= 0}
    if not away:
        return None
    best = min(away, key=away.get)
    return next((s["kind"] for s in steps if s["name"] == best), None)


def lines(scene, rows):
    out = [f"TABLE {scene['label']} mode={scene['mode']} marking={scene['marking']}"]
    for r in rows:
        out.append(
            f"  {r['step']:<22} open {r['open']:>4}s  picture {'yes' if r['picture'] else 'NO ':<3} after {r['after'] if r['after'] is not None else '-':>4}"
            f"  of {r['pictures']:>2}: right {r['right']} behind {r['behind']} black {r['black']}  cursor {r['cursor']:<5} text {'yes' if r['text'] else 'NO '}  wrong time {r['wrongTime']}"
        )
    good = sum(r["picture"] for r in rows)
    out.append(f"  SUM pictures {good}/{len(rows)} text {sum(r['text'] for r in rows)}/{len(rows)}")
    return out
