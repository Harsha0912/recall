import RecallCore

/// The settings in effect, one line per area, for `recall config show`.
/// The skip lists (apps, sites, private window words) are printed after.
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
            "Audio:         kept \(retention.audioDays) days. Text is kept forever.",
            "Server:        " + serverLine(config.server),
            "Hot keys:      " + hotKeyLine(config.hotKeys),
        ]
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
        return "pause \(pause), call mode \(callMode)"
    }
}
