import SwiftUI

@MainActor
struct TimelineSoundNotes: View {
    let player: TimelinePlayerModel

    var body: some View {
        if player.sound == .asking { warning }
        if player.playing, player.sound == .on, let status = player.soundPlan?.status,
            !status.isEmpty
        {
            Text(status.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("recall.search.timeline.sound.status")
        }
    }

    private var warning: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                icon
                lines
                Spacer(minLength: 6)
                buttons
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 10) {
                    icon
                    lines.fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    buttons
                }
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recall.search.timeline.sound.ask")
    }

    private var icon: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(player.soundPlan?.warning ?? [], id: \.self) { Text($0) }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recall.search.timeline.sound.warning")
    }

    @ViewBuilder private var buttons: some View {
        Button("Cancel", action: player.cancelSound)
            .fixedSize()
            .accessibilityIdentifier("recall.search.timeline.sound.cancel")
        Button("Play Sound", action: player.allowSound)
            .fixedSize()
            .accessibilityIdentifier("recall.search.timeline.sound.allow")
    }
}
