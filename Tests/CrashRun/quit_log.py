import sys


def put(path, *changes):
    text = open(path).read()
    for old, new in changes:
        assert text.count(old) == 1, (path, old, text.count(old))
        text = text.replace(old, new)
    open(path, "w").write(text)


def note(words):
    return f'FileHandle.standardError.write(Data("QUITLOG \\(Date().timeIntervalSince1970) {words}\\n".utf8))\n'


line = "        let closing = remoteAccess.shutdown()\n"
idle = "            await coordinator.idle()\n"
closed = "            let stopped = await closing.value\n"
reply = "            NSApp.reply(toApplicationShouldTerminate: stopped)\n"
put(
    "Sources/RecallApp/AppDelegate.swift",
    (line, "        " + note("quit asked") + line),
    (idle, idle + "            " + note("all parts idle")),
    (closed, closed + "            " + note("remote access closed \\(stopped)")),
    (reply, "            atexit { " + note("leaving").strip() + " }\n" + reply + "            " + note("answered macOS")),
)
stopping = "            let stopping = Task { await source.stop() }\n"
late = "            notAnswering[index] = nil\n            let unfinished = pending.removeValue(forKey: index)\n"
starting = "        let order = nextChange()\n        confirmedPaused.remove(index)\n"
switched = "        switch answer {\n        case .success:\n            startWorked(index)\n"
put(
    "Sources/RecallKit/LiveSources.swift",
    (stopping, "            " + note("stop begins \\(source.name)") + stopping),
    (late, "            " + note("stop ends \\(source.name) in time \\(inTime)") + late),
    (starting, "        " + note("start begins \\(source.name)") + starting),
    (switched, "        " + note("start ends \\(source.name)") + switched),
)
running = "        running.cancel()\n        await engine?.stop()\n        await running.value\n"
put(
    "Sources/RecallKit/EmbeddingIndexer.swift",
    (running, "        running.cancel()\n        " + note("index loop cancelled") + "        await engine?.stop()\n        " + note("helper told to stop") + "        await running.value\n        " + note("index loop ended")),
)
begun = "        try process.run()\n"
stop = "    func stop() {\n"
put(
    "Sources/RecallEmbeddings/WorkerProcess.swift",
    (begun, begun + "        " + note("helper \\(process.processIdentifier) started")),
    (stop, stop + "        " + note("helper \\(process.processIdentifier) stop, running \\(process.isRunning)")),
)
began = "            self.engine = engine\n"
heard = "                let samples = resampler.convert(buffer)\n"
ended = "            SafeAudioEngine.stop(engine)\n            self.engine = nil\n"
opening = "            do {\n                try SafeAudioEngine.start(engine)\n"
owner = "final class MicrophoneInput: AudioInput, @unchecked Sendable {\n"
put(
    "Sources/RecallAudio/MicrophoneInput.swift",
    (owner, "private let heardPieces = OSAllocatedUnfairLock<Int>(initialState: 0)\n\n" + owner),
    (heard, "                heardPieces.withLock { $0 += 1 }\n" + heard),
    (opening, "            heardPieces.withLock { $0 = 0 }\n" + opening),
    (began, began + "            " + note("microphone started")),
    (
        ended,
        "            let pieces = heardPieces.withLock { $0 }\n            "
        + note("microphone stop begins after \\(pieces) pieces")
        + ended
        + "            "
        + note("microphone stop ended"),
    ),
)
