import pathlib
import shutil
import sys

here = pathlib.Path(__file__).resolve().parent
root = pathlib.Path(sys.argv[1]).resolve()
target = root / "Tests/SearchContest"
target.mkdir(parents=True, exist_ok=True)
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
