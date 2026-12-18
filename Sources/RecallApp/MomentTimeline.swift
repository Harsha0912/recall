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
                HStack(alignment: .top, spacing: 14) {
                    if !evidence.selection.stretches.isEmpty { stage }
                    transcript(evidence)
                        .frame(
                            maxWidth: evidence.selection.stretches.isEmpty
                                ? .infinity : player.expanded ? 340 : 250
                        )
                }
                .padding(14)
                .frame(maxHeight: .infinity)
                if !evidence.selection.stretches.isEmpty {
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
                Text("Timeline").font(.headline)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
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
                        Label("Looking for saved frames", systemImage: "hourglass")
                    } description: {
                        Text("This part was recorded recently, so its frames may still be saving.")
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.saving")
                case .missing:
                    ContentUnavailableView {
                        Label("No saved frame", systemImage: "display")
                    } description: {
                        Text("Recall has no screen frame for this part of the timeline.")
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
                        Text("No screen moment is selected for this part of the timeline.")
                    }
                    .accessibilityIdentifier("recall.search.timeline.frame.speech")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.06)))
        .overlay(alignment: .bottomLeading) {
            if player.image != nil, let frame = player.frame {
                Text(frame.record.capturedAt, format: .dateTime.hour().minute().second())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(8)
                    .accessibilityHidden(true)
            }
        }
    }

    private func transcript(_ evidence: TimelineEvidence) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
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
        .accessibilityLabel("Selected moments")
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
