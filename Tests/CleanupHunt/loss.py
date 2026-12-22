import pathlib, sys
p = pathlib.Path(sys.argv[1]); s = p.read_text()
def sub(a, b):
    global s
    assert s.count(a) == 1, a
    s = s.replace(a, b)
sub("            interval: 2,\n            isTrusted: { true }\n", "            interval: 2,\n            isTrusted: { true },\n            onReport: { quiet.reported($0) }\n")
sub("        let screen = LossScreen(name)\n", "        let screen = LossScreen(name)\n        let begun = Date()\n        let quiet = QuietWatch(isAway: { false }) { stop in print(name, Int(Date().timeIntervalSince(begun)), stop.map { \"NOTICE \\($0.part)\" } ?? \"cleared\") }\n        quiet.use(limits: .standard(captureInterval: 2), pictures: nil)\n        quiet.expect(.init(text: true))\n        quiet.start()\n")
i = s.index("        if environment[\"PERF_SCENES\"] != \"ordinary\"")
j = s.index("        remote?.stop()")
s = s[:i] + "        try await scene(\"errors x8\", serve, socket, calls: errors, clients: 8, atLeast: 12)\n        try await scene(\"after\", serve, socket, calls: [], clients: 0, atLeast: 30)\n        _ = ordinary\n" + s[j:]
p.write_text(s)
