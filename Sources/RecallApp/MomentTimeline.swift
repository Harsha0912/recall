import RecallKit
import RecallStorage
import SwiftUI

@MainActor
struct MomentTimeline: View {
    let items: [RecallKit.SearchItem]
    let context: CaptureContext
    let canAccess: @MainActor () -> Bool
    let onBack: () -> Void
    var offloaded: OffloadedMedia?
    let player: TimelinePlayerModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if player.loading {
                ProgressView("Opening timeline…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let message = player.notice {
                Label(message, systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.canShow, let evidence = player.evidence {
                let staged = player.recent != nil || !evidence.selection.stretches.isEmpty
                HStack(alignment: .top, spacing: 14) {
                    if staged { stage }
                    transcript(evidence)
                        .frame(maxWidth: staged ? player.expanded ? 340 : 250 : .infinity)
                }
                .padding(14)
                .frame(maxHeight: .infinity)
                if let recent = player.recent {
                    Divider()
                    recentControls(evidence, recent: recent)
                } else if staged {
                    Divider()
                    controls(evidence)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .tint(.blue)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TimelineWindowSize(expanded: player.expanded))
        .task(id: ObjectIdentifier(player)) {
            await player.load(
                items: items,
                context: context,
                offloaded: offloaded,
                canAccess: canAccess
            )
        }
        .onDisappear { player.stop() }
    }

    private var subtitle: String? {
        guard player.canShow, let evidence = player.evidence else { return nil }
        if let recent = player.recent, let window = player.window {
            let from = window.start.formatted(date: .omitted, time: .standard)
            let to = window.end.formatted(date: .omitted, time: .standard)
            let shown = evidence.lines.count
            let count = shown == 1 ? "1 moment" : "\(shown) moments"
            return "\(RecentReplay.title(recent.seconds)) · \(from) to \(to) · \(count)"
        }
        let shown = evidence.lines.count
        var parts = [shown == 1 ? "1 moment" : "\(shown) moments"]
        if let first = evidence.selection.stretches.first,
            let last = evidence.selection.stretches.last
        {
            let day = first.start.formatted(.dateTime.month(.abbreviated).day())
            let from = first.start.formatted(date: .omitted, time: .standard)
            let to = last.end.formatted(date: .omitted, time: .standard)
            parts.append(first.start == last.end ? "\(day), \(from)" : "\(day), \(from) to \(to)")
        }
        if !evidence.unavailable.isEmpty { parts.append("\(evidence.unavailable.count) not shown") }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button {
                player.stop()
                onBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 30, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to search results")
            .accessibilityIdentifier("recall.search.timeline.back")
            .help("Back to search results")
            VStack(alignment: .leading, spacing: 4) {
                Text(player.recent == nil ? "Timeline" : "Replay").font(.headline)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let recent = player.recent {
                Picker(
                    "Replay length",
                    selection: Binding(get: { recent.seconds }, set: { player.chooseSpan($0) })
                ) {
                    ForEach(RecentReplay.spans, id: \.self) { span in
                        Text(RecentReplay.label(span)).tag(span)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(!player.canShow)
                .accessibilityIdentifier("recall.search.timeline.span")
                .help("How far back to replay")
            }
            Button {
                player.expanded.toggle()
            } label: {
                Image(
                    systemName: player.expanded
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                )
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.expanded ? "Shrink timeline" : "Expand timeline")
            .accessibilityIdentifier("recall.search.timeline.expand")
            .help(player.expanded ? "Shrink timeline" : "Expand timeline")
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Encrypted recording")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var stage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.08))
            if let image = player.image, let label = player.frameAccessibilityLabel {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityIdentifier("recall.search.timeline.frame")
                    .accessibilityLabel(Text(label))
            } else {
                switch player.frameStage {
                case .shown:
                    EmptyView()
                case .loading:
                    if !player.playing { ProgressView() }
                case .failed:
                    ContentUnavailableView {
                        Label("Frame not shown", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(player.frameMessage ?? "This frame is no longer available.")
                    } actions: {
                        Button("Try Again") { player.retryFrame() }
                            .accessibilityIdentifier("recall.search.timeline.frame.retry")
                    }
                case .saving:
                    ContentUnavailableView {
                        Label(
                            player.recent == nil
                                ? "Looking for saved frames" : "Waiting for a saved screen",
                            systemImage: "hourglass"
                        )
                    } description: {
                        Text(
                            player.recent == nil
                                ? "Recall is checking whether frames for this part have been saved."
                                : "Recording is on. A new frame usually appears a few seconds after capture, unless the screen is still or shows something Recall leaves out."
                        )
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.saving")
                case .missing:
                    ContentUnavailableView {
                        Label(
                            player.recent == nil ? "No saved frame" : "Nothing saved here",
                            systemImage: "display"
                        )
                    } description: {
                        Text(missingText)
                    } actions: {
                        if player.canCheckAgain {
                            Button("Check Again") { player.checkAgain() }
                                .accessibilityIdentifier("recall.search.timeline.frame.check")
                        }
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.missing")
                case .speechOnly:
                    ContentUnavailableView {
                        Label("Speech only", systemImage: "waveform")
                    } description: {
                        Text(
                            player.recent == nil
                                ? "No screen moment is selected for this part of the timeline."
                                : "No screen was saved at this time. Speech plays on."
                        )
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.speech")
                case .checking:
                    ContentUnavailableView {
                        Label("Checking for saved screen", systemImage: "magnifyingglass")
                    } description: {
                        Text("Recall has not found a saved screen for this time yet.")
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.checking")
                case .paused:
                    ContentUnavailableView {
                        Label("Recording is paused", systemImage: "pause.circle")
                    } description: {
                        Text(pausedText)
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.paused")
                case .screenOff:
                    ContentUnavailableView {
                        Label(
                            "Screen recording is off",
                            systemImage: "display.trianglebadge.exclamationmark"
                        )
                    } description: {
                        Text("Recall is not saving the screen now.")
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.off")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.06)))
        .overlay(alignment: .bottomLeading) {
            if player.image != nil, let frame = player.frame {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    frameTime(frame.record.capturedAt, age: player.frameAge(at: tick.date))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(8)
                .accessibilityHidden(true)
            }
        }
    }

    private func frameTime(_ captured: Date, age: TimeInterval?) -> Text {
        guard let age, age >= 1 else {
            return Text(captured, format: .dateTime.hour().minute().second())
        }
        let ago = TimelineClock.elapsed(age)
        return Text("\(captured, format: .dateTime.hour().minute().second()) · \(ago) ago")
    }

    private var pausedText: String {
        guard let last = player.lastFrameAt else {
            return "Nothing new is being saved. Resume recording from the Recall menu."
        }
        let time = last.formatted(date: .omitted, time: .standard)
        return "The last screen was saved at \(time). Resume recording from the Recall menu."
    }

    private var missingText: String {
        guard let recent = player.recent else {
            return "Recall has no screen frame for this part of the timeline."
        }
        if player.isLive, let last = player.lastFrameAt {
            let time = last.formatted(date: .omitted, time: .standard)
            return
                "No new screen since \(time). The screen may be idle or showing something Recall leaves out."
        }
        return "Recall saved no screen at this time in \(RecentReplay.phrase(recent.seconds))."
    }

    private func transcript(_ evidence: TimelineEvidence) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if let recent = player.recent, evidence.lines.isEmpty {
                        Label(
                            "Nothing saved in \(RecentReplay.phrase(recent.seconds)) yet.",
                            systemImage: "clock"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .accessibilityIdentifier("recall.search.timeline.recent.empty")
                    }
                    ForEach(Array(evidence.lines.enumerated()), id: \.element.id) { index, line in
                        let current = line.source == player.currentLine
                        Button {
                            player.seek(toLine: line.source)
                        } label: {
                            row(line, current: current)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("recall.search.timeline.line.\(index)")
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .id(line.source)
                    }
                    ForEach(evidence.unavailable) { missing in
                        Label(missing.reason.message, systemImage: missing.track.symbol)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(
                                        .primary.opacity(0.18),
                                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                                    )
                            )
                            .help(missing.time.formatted(date: .abbreviated, time: .standard))
                    }
                }
            }
            .onChange(of: player.currentLine, initial: true) {
                if let current = player.currentLine { proxy.scrollTo(current, anchor: .center) }
            }
        }
        .accessibilityLabel(player.recent == nil ? "Selected moments" : "Recent moments")
    }

    private func row(_ line: TimelineLine, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: line.source.track.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(line.source.track.color)
                    .accessibilityHidden(true)
                Text(line.title).font(.caption.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                Text(line.start, format: .dateTime.hour().minute().second())
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(.secondary)
            Text(line.text.isEmpty ? "No text was captured for this moment." : line.text)
                .font(.callout)
                .lineLimit(line.source.track == .screen ? 4 : 8)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if player.silent.contains(line.source) {
                Label(
                    "Audio is no longer available. Your transcript is still here.",
                    systemImage: "speaker.slash"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(
            current ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private func controls(_ evidence: TimelineEvidence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button {
                    player.togglePlayback()
                } label: {
                    Image(systemName: player.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 13))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel(player.playing ? "Pause" : "Play selected moments")
                .accessibilityIdentifier("recall.search.timeline.play")
                Text(
                    "\(TimelineClock.elapsed(player.offset)) / "
                        + TimelineClock.elapsed(evidence.selection.length)
                )
                .font(.callout.monospacedDigit())
                if let place = player.place {
                    Text(place.time, format: .dateTime.hour().minute().second())
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("recall.search.timeline.time")
                }
                if player.preparing { ProgressView().controlSize(.small) }
                if player.hasSpeech { soundButton }
                if player.audible {
                    Text("Audio recording is paused while sound plays.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 10) {
                    hint("space", "Play")
                    hint("← →", "Scrub")
                    hint("↑ ↓", "Moment")
                    hint("F", "Expand")
                    if player.hasSpeech { hint("M", "Sound") }
                    hint("esc", "Back")
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            if player.sound == .asking { soundWarning }
            MomentTimelineTracks(
                evidence: evidence,
                offset: player.offset,
                silent: player.silent,
                seek: player.seek(to:),
                step: player.step(by:)
            )
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private var soundButton: some View {
        let on = player.sound == .on
        return Button(action: player.toggleSound) {
            Label(
                on ? "Sound On" : "Muted",
                systemImage: on ? "speaker.wave.2.fill" : "speaker.slash"
            )
        }
        .controlSize(.small)
        .accessibilityLabel(on ? "Mute timeline sound" : "Turn on timeline sound")
        .accessibilityIdentifier("recall.search.timeline.sound")
        .help(on ? "Mute the timeline" : "Play the selected speech out loud")
    }

    private var soundWarning: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Incoming audio is not recorded while timeline sound plays.")
                .font(.callout)
                .accessibilityIdentifier("recall.search.timeline.sound.warning")
            Spacer(minLength: 6)
            Button("Cancel", action: player.cancelSound)
                .accessibilityIdentifier("recall.search.timeline.sound.cancel")
            Button("Play Sound", action: player.allowSound)
                .accessibilityIdentifier("recall.search.timeline.sound.allow")
        }
        .controlSize(.small)
        .padding(8)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recall.search.timeline.sound.ask")
    }

    private func recentControls(_ evidence: TimelineEvidence, recent: RecentReplay)
        -> some View
    {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    replayButton(recent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            player.isLive ? tick.date : player.clock ?? tick.date,
                            format: .dateTime.hour().minute().second()
                        )
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .accessibilityIdentifier("recall.search.timeline.time")
                        liveState(at: tick.date)
                    }
                    .frame(minWidth: 112, alignment: .leading)
                    if player.preparing { ProgressView().controlSize(.small) }
                    if player.hasSpeech { soundButton }
                    if player.audible {
                        Text("Audio recording is paused while sound plays.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 10) {
                        hint("space", player.isLive ? "Replay" : "Play")
                        hint("← →", "Scrub")
                        hint("L", "Live")
                        if player.hasSpeech { hint("M", "Sound") }
                        hint("esc", "Back")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }
                if player.sound == .asking { soundWarning }
                recentNote(recent, at: tick.date)
                if evidence.selection.stretches.isEmpty {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(
                            .primary.opacity(0.25),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                        )
                        .frame(height: 30)
                        .accessibilityHidden(true)
                } else {
                    MomentTimelineTracks(
                        evidence: evidence,
                        offset: player.offset,
                        silent: player.silent,
                        seek: player.seek(to:),
                        step: player.step(by:)
                    )
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private func replayButton(_ recent: RecentReplay) -> some View {
        let label =
            player.playing
            ? "Pause"
            : player.isLive ? "Replay \(RecentReplay.phrase(recent.seconds))" : "Play"
        return Button {
            player.togglePlayback()
        } label: {
            Image(
                systemName: player.playing
                    ? "pause.fill" : player.isLive ? "gobackward" : "play.fill"
            )
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 40, height: 40)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .disabled(!player.hasRecentContent)
        .accessibilityLabel(label)
        .accessibilityIdentifier("recall.search.timeline.play")
        .help(label)
    }

    @ViewBuilder
    private func liveState(at now: Date) -> some View {
        if player.isLive {
            HStack(spacing: 6) {
                Label("Live", systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("recall.search.timeline.live")
                switch player.captureState {
                case .paused:
                    Text("recording paused").font(.caption).foregroundStyle(.orange)
                case .screenOff:
                    Text("screen recording off").font(.caption).foregroundStyle(.orange)
                case .recording, nil:
                    if let age = player.frameAge(at: now), age >= RecentReplay.savingLag {
                        Text("screen \(TimelineClock.elapsed(age)) old")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                Text("\(TimelineClock.elapsed(player.behind(at: now) ?? 0)) behind live")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("Go Live", action: player.goLive)
                    .controlSize(.small)
                    .accessibilityIdentifier("recall.search.timeline.golive")
                    .help("Jump to now and follow along")
            }
        }
    }

    @ViewBuilder
    private func recentNote(_ recent: RecentReplay, at now: Date) -> some View {
        if let stale = player.staleSince {
            Label(
                "Recall could not check for changes since \(stale.formatted(date: .omitted, time: .standard)). Showing what was already loaded.",
                systemImage: "exclamationmark.arrow.triangle.2.circlepath"
            )
            .font(.caption)
            .foregroundStyle(.orange)
            .accessibilityIdentifier("recall.search.timeline.recent.stale")
        } else if !player.hasRecentContent {
            HStack(spacing: 8) {
                Text("Nothing to replay from \(RecentReplay.phrase(recent.seconds)) yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let wider = recent.wider {
                    Button("Show \(RecentReplay.phrase(wider))") { player.chooseSpan(wider) }
                        .controlSize(.small)
                        .accessibilityIdentifier("recall.search.timeline.span.wider")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("recall.search.timeline.recent.nothing")
        } else if player.awaitingSpeech(at: now) {
            Label("Speech can take a few seconds to appear.", systemImage: "waveform")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("recall.search.timeline.recent.speech")
        }
    }

    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 4).frame(height: 16)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            Text(title)
        }
        .fixedSize()
    }
}
