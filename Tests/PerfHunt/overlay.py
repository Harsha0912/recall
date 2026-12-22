import pathlib, shutil, sys

here = pathlib.Path(__file__).resolve().parent
root = pathlib.Path(sys.argv[1]).resolve()
target = root / "Tests/PerfHunt"
target.mkdir(parents=True, exist_ok=True)
for file in here.glob("*.swift"):
    if file.parent != target:
        shutil.copy(file, target / file.name)
app = target / "App"
shutil.rmtree(app, ignore_errors=True)
shutil.copytree(root / "Sources/RecallApp", app)
(app / "main.swift").unlink()
manifest = root / "Package.swift"
text = manifest.read_text()
if 'name: "PerfHunt"' not in text:
    anchor = '        .target(\n            name: "RecallTestSupport",'
    assert text.count(anchor) == 1
    text = text.replace(anchor, """        .executableTarget(
            name: "PerfHunt",
            dependencies: [
                "RecallKit", "RecallCore", "RecallStorage", "RecallServer", "RecallEmbeddings",
                "RecallAudio", "RecallDrive", "RecallScreen",
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "SQLCipher", package: "SQLCipher.swift"),
            ],
            path: "Tests/PerfHunt",
            exclude: ["overlay.py"],
            swiftSettings: [
                .swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals"),
                .enableUpcomingFeature("IsolatedDefaultValues"),
                .enableUpcomingFeature("DisableOutwardActorInference"),
                .enableUpcomingFeature("InferSendableFromCaptures"),
            ]
        ),

""" + anchor)
    manifest.write_text(text)
if not (target / "overlay.py").exists():
    shutil.copy(here / "overlay.py", target / "overlay.py")
source = root / "Sources/RecallStorage/Database.swift"
text = source.read_text()
source.write_text(text.replace("    private let handle: OpaquePointer", "    let handle: OpaquePointer"))
readers = root / "Sources/RecallStorage/ReadConnections.swift"
idle, drop = "[]", ""
if readers.exists():
    text = readers.read_text()
    readers.write_text(text.replace("    private var idle: [Database]", "    var idle: [Database]"))
    idle, drop = "database.database.readers?.idle ?? []", "database.database.readers = nil"
(target / "PerfReaders.swift").write_text(f"""@testable import RecallStorage

enum PerfReaders {{
    static func idle(_ database: RecallDatabase) -> [Database] {{ {idle} }}
    static func drop(_ database: RecallDatabase) {{ {drop} }}
}}
""")
