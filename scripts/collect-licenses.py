#!/usr/bin/python3 -IB
import argparse
import json
import re
import sys
from pathlib import Path

NOTICE = re.compile(r"(licen[sc]e|notice|copying|copyright|third-?party-?licenses?)([-_. ].*)?", re.IGNORECASE)
RULE = "=" * 78
HEADING = "Recall and the software it includes"
NOT_BUILT = {
    "FluidAudio": {
        "JapaneseG2P-LICENSE.md", "KokoroANE-v3", "KokoroAneSpanishFrenchG2P-LICENSE.md",
        "LuxTtsEnglishG2P-LICENSE.md", "NemoTextProcessing-LICENSE.md",
    }
}


class Missing(Exception):
    pass


def texts(folder, skipped=frozenset()):
    found = []
    for item in sorted(folder.iterdir(), key=lambda path: path.name.lower()):
        if not NOTICE.fullmatch(item.name):
            continue
        if item.is_dir():
            found += [
                path for path in sorted(item.rglob("*"))
                if path.is_file() and path.relative_to(item).parts[0] not in skipped
            ]
        elif item.is_file():
            found.append(item)
    return found


def read(path):
    text = path.read_text(encoding="utf-8").strip()
    if not text:
        raise Missing(f"{path.name} is empty")
    return text


def collect(own, resolved, checkouts, extra):
    sections = [("Recall", [("LICENSE", read(own))])]
    pins = json.loads(resolved.read_text())["pins"]
    if not pins:
        raise Missing("Package.resolved lists no packages")
    for pin in sorted(pins, key=lambda pin: pin["identity"]):
        location = pin["location"].rstrip("/").removesuffix(".git")
        name = location.rsplit("/", 1)[-1]
        folder = checkouts / name
        found = texts(folder, NOT_BUILT.get(name, frozenset())) if folder.is_dir() else []
        if not any(path.name.lower().startswith("licen") for path in found if path.parent == folder):
            raise Missing(f"{name} has no license text in {checkouts.name}")
        version = pin["state"].get("version") or pin["state"]["revision"][:12]
        sections.append((f"{name} {version}\n{location}", [(str(p.relative_to(folder)), read(p)) for p in found]))
    for folder in sorted(path for path in extra.iterdir() if path.is_dir()):
        found = sorted(folder.glob("*.txt"))
        if not found:
            raise Missing(f"{folder.name} has no license text")
        for path in found:
            title = folder.name if path.stem == folder.name else f"{path.stem}, part of {folder.name}"
            sections.append((title, [(path.name, read(path))]))
    lines = [HEADING, ""]
    lines += [f"- {title.splitlines()[0]}" for title, _ in sections]
    for title, files in sections:
        lines += ["", RULE, title, RULE]
        for name, text in files:
            lines += ["", f"[{name}]", "", text]
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--checkouts", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    root = Path(__file__).resolve().parent.parent
    parser.add_argument("--root", type=Path, default=root)
    args = parser.parse_args(argv)
    try:
        text = collect(args.root / "LICENSE", args.root / "Package.resolved", args.checkouts, args.root / "scripts" / "licenses")
    except (Missing, OSError, ValueError, KeyError) as error:
        print(f"error: could not collect the license notices: {error}", file=sys.stderr)
        return 1
    args.out.write_text(text, encoding="utf-8")
    print(f"==> License notices for {text.count(chr(10) + RULE) // 2} pieces of software")
    return 0


if __name__ == "__main__":
    sys.exit(main())
