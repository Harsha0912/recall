import pathlib
import shutil
import sys

here = pathlib.Path(__file__).resolve().parent
root = pathlib.Path(sys.argv[1]).resolve()
target = root / "Tests/SearchContest"
target.mkdir(parents=True, exist_ok=True)
before = not (root / "Sources/RecallApp/SearchMatches.swift").exists()
panel = root / "Sources/RecallApp/PanelSearch.swift"
if before:
    shutil.copy(here.parents[1] / "bench/search-contest/before/main.swift", target / "main.swift")
else:
    for file in here.glob("*.swift"):
        if file.parent != target:
            shutil.copy(file, target / file.name)
    meaning = (root / "Sources/RecallKit/MeaningSearch.swift").read_text()
    if "struct Nearest" in meaning:
        trace = target / "Trace.swift"
        text = trace.read_text()
        for call in ("nearestMoments(to: query, filter: VectorFilter(), limit: everything)",
                     "nearestTranscripts(to: query, filter: VectorFilter(), limit: everything)"):
            assert text.count(call) == 1
            text = text.replace(call, call + ".matches")
        trace.write_text(text)
    asked = (root / "Sources/RecallKit/SearchRequest.swift").read_text()
    if "var askedAt" in asked:
        doors = target / "Doors.swift"
        text = doors.read_text()
        empty = "_ now: Date) {\n}"
        assert text.count(empty) == 1
        doors.write_text(text.replace(empty, "_ now: Date) {\n    request.askedAt = now\n    request.newerFirst = NewerFirst.forApps\n}"))
    matches = (root / "Sources/RecallApp/SearchMatches.swift").read_text()
    end = matches.index("struct SearchMatches")
    (target / "LastWord.swift").write_text(matches[:end])
shutil.copy(panel, target / "PanelSearch.swift")
manifest = root / "Package.swift"
text = manifest.read_text()
if 'name: "SearchContest"' not in text:
    anchor = '        .target(\n            name: "RecallTestSupport",'
    assert text.count(anchor) == 1
    added = """        .executableTarget(
            name: "SearchContest",
            dependencies: [
                "RecallKit", "RecallCore", "RecallStorage", "RecallServer", "RecallEmbeddings",
            ],
            path: "Tests/SearchContest",
            exclude: ["overlay.py"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

"""
    manifest.write_text(text.replace(anchor, added + anchor))
if not (target / "overlay.py").exists():
    shutil.copy(here / "overlay.py", target / "overlay.py")
