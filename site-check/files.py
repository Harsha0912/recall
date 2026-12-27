"""Packs and unpacks the exact website files, so that only what differs from the live page becomes public.

files.py pack <finished site folder> <live copy folder> <out folder>   on our own Mac: list.json and the new files
files.py list <out folder>                                             the paths that must come from the live page
files.py verify <out folder> <www folder>                              on the test Mac: every file is byte for byte right, links lead somewhere
"""
import hashlib, html.parser, json, pathlib, shutil, sys


def sums(folder):
    folder = pathlib.Path(folder)
    return {str(p.relative_to(folder)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(folder.rglob("*")) if p.is_file() and p.name != ".DS_Store"}


class Links(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids, self.refs = set(), []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if a.get("id"):
            self.ids.add(a["id"])
        self.refs += [a[k] for k in ("href", "src", "poster") if a.get(k)]


way = sys.argv[1]
if way == "pack":
    done, live, out = map(pathlib.Path, sys.argv[2:5])
    if out.exists():
        sys.exit(f"STOPPED: {out} is already there")
    new, old = sums(done), sums(live)
    fresh = [p for p in new if new[p] != old.get(p) or p.endswith('.html')]
    for p in fresh:
        (out / "files" / p).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(done / p, out / "files" / p)
    (out / "list.json").write_text(json.dumps({"sums": new, "fresh": fresh}, indent=1))
    print("new or changed:", *fresh, sep="\n  ")
elif way == "list":
    d = json.loads((pathlib.Path(sys.argv[2]) / "list.json").read_text())
    print(*[p for p in d["sums"] if p not in d["fresh"]], sep="\n")
elif way == "verify":
    want, www, bad = json.loads((pathlib.Path(sys.argv[2]) / "list.json").read_text())["sums"], pathlib.Path(sys.argv[3]), 0
    have = sums(www)
    for p, s in want.items():
        if have.get(p) != s:
            print("MISS file", p, "is missing" if p not in have else "differs"); bad += 1
    for page in [p for p in want if p.endswith(".html")]:
        found = Links(); found.feed((www / page).read_text())
        for ref in found.refs:
            if "://" in ref or ref.startswith(("mailto:", "data:")):
                continue
            path, _, part = ref.partition("#")
            path = path.lstrip("/")
            if path and not (www / path).exists() and not (www / (path + ".html")).exists():
                print("MISS link", page, ref); bad += 1
            if not path and part and part not in found.ids:
                print("MISS jump", page, ref); bad += 1
    print("GOOD" if not bad else "MISS", f"files: {len(want)} files, {bad} faults")
    sys.exit(bad > 0)
