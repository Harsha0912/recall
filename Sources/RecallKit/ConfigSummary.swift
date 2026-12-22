import Foundation
import RecallCore

public enum ConfigSummary {
    public static func lines(config: RecallConfig, hardware: HardwareTier) -> [String] {
        let tier = config.transcriptionTier.resolved(for: hardware)
        let defaults = TierDefaults.forTier(tier)
        let visual = VisualRecordPolicy.resolve(config: config, hardware: hardware)
        let retention = RetentionPolicy.resolve(config: config, hardware: hardware)
        let multilingual = config.audio.multilingual ?? false
        return [
            "Capture every: \(config.captureInterval) s",
            "Tier:          \(tier.rawValue) (setting \(config.transcriptionTier.rawValue))",
            "Transcription: "
                + (multilingual ? "Parakeet v3 (multilingual)" : "Parakeet v2 (English)")
                + ", speaker names relabelled after each stretch: "
                + (defaults.relabelsSpeakers ? "yes" : "no (live names only)"),
            "Visual record: \(visual.enabled ? "on" : "off"), scale \(visual.resolutionScale), "
                + "up to \(visual.maxFramesPerSecond) frames/s, kept \(retention.videoDays) days",
            "Audio:         kept \(retention.audioDays) days. Text is kept "
                + (retention.textDays.map { "\($0) days." } ?? "forever."),
            "Storage:       " + storageLine(retention),
            "Server:        " + serverLine(config.server),
            "Hot keys:      " + hotKeyLine(config.hotKeys),
            "Screen filter, apps:  " + listLine(config.claudeHidden.bundleIDs),
            "Screen filter, sites: " + listLine(config.claudeHidden.hosts),
            "Applies to Claude and other Recall MCP clients, recall context, recall search "
                + "and the full-token API.",
            "Recording, audio transcripts and the local search panel and page stay unchanged.",
            "Timed screen filters: "
                + listLine(
                    config.claudeHidden.activeAppHides().compactMap { app in
                        app.until.map { "\(app.bundleID) until \($0.ISO8601Format())" }
                    }
                ),
            "Screen content captured during a timer stays hidden after it ends.",
            "Changes apply on the next request or context copy.",
        ]
    }

    private static func listLine(_ items: [String]) -> String {
        items.isEmpty ? "none" : items.joined(separator: ", ")
    }

    private static func storageLine(_ retention: RetentionPolicy) -> String {
        guard let budget = retention.budgetBytes else { return "no budget" }
        let fit = retention.fitsFreeSpace ? ", or what it already uses when space is low" : ""
        return "budget \(Bytes.text(budget))\(fit); when full, the oldest video goes first, then "
            + "the oldest audio, "
            + (retention.deletesOldTextWhenFull ? "then the oldest text" : "and text is kept")
    }

    private static func serverLine(_ server: ServerSettings) -> String {
        guard server.isEnabled else { return "off" }
        let origins = server.allowedOrigins ?? []
        return "on at 127.0.0.1:\(server.resolvedPort), browser origins allowed: "
            + (origins.isEmpty ? "none" : origins.joined(separator: ", "))
    }

    private static func hotKeyLine(_ keys: HotKeySettings) -> String {
        let pause = keys.pauseCombo?.text ?? "off"
        let callMode = keys.callModeCombo?.text ?? "off"
        let search = keys.searchCombo?.text ?? "off"
        let context = keys.contextCombo?.text ?? "off"
        let pin = keys.pinCombo?.text ?? "off"
        let replay = keys.replayCombo?.text ?? "off"
        return "pause \(pause), call mode \(callMode), search \(search), context \(context), "
            + "pin \(pin), replay \(replay)"
    }
}
