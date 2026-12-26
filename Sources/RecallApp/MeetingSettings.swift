import AppKit
import SwiftUI

struct MeetingSettings: View {
    let controller: MeetingController
    let manual: Bool
    let caption: String?
    var mark: SettingsMark?
    let review: (MeetingReview) -> Void
    static let anyCallNote =
        "When an app or a browser uses your microphone and plays sound for about 5 seconds, Recall asks once if you’re on a call. Nothing changes until you choose Record It. Then Recall records both sides until the call ends. In a browser that is the sound of every tab. If your settings leave out private windows, a browser call uses only your microphone. It also asks about apps below that show Off, unless you turned them off yourself. Google Meet is the exception: Recall doesn’t read which site a browser call is on, so choose Not for that browser instead."

    static let soundNote =
        "Recall can add sound from the entire meeting app, including other windows. This may include other people. Get their consent first. Zoom asks every time, and its notes use only your microphone until the call is confirmed. Google Meet, in Chrome and Safari, also asks every time. If your settings leave out private windows, its notes use only your microphone, because Recall can’t always tell if a hidden browser window is private. Then there is no offer while the microphone is off. If your settings include private windows, Recall records sound from every tab in that browser, private windows too, until the call ends. Another call in that browser can keep it going."

    var body: some View {
        Section("Meeting notes") {
            Text(
                "Choose which apps can offer notes. Recall checks local microphone activity and call status. No bot joins your call."
            )
            .foregroundStyle(.secondary)
            .marked(.meetingNotes, mark)
            if #available(macOS 14.2, *) {
                if controller.offersAnyCall { AnyCallSettings(controller: controller) }
                ForEach(MeetingApp.allCases, id: \.self) { app in
                    Picker(
                        app.displayName,
                        selection: Binding(
                            get: { controller.preferences[app] ?? .off },
                            set: { controller.set($0, for: app) }
                        )
                    ) {
                        Text("Off").tag(MeetingPreference.off)
                        Text("Ask me").tag(MeetingPreference.ask)
                        if !app.asksEveryTime {
                            Text("Always during detected calls").tag(MeetingPreference.always)
                        }
                    }
                }
                Text(Self.soundNote)
                    .foregroundStyle(.secondary)
                Text(
                    "Detection can miss a call or mistake an audio check for a meeting. If confirmation is lost, automatic audio stops. Normal Recall recording continues."
                )
                .foregroundStyle(.secondary)
                if manual {
                    Label(
                        "Manual Call Mode is on. It can include sound from other apps. Meeting detection is paused.",
                        systemImage: "speaker.wave.2"
                    )
                } else if controller.configured && !controller.monitoring {
                    Label(
                        "Detection is paused. Recall needs an open library, active recording and a confirmed unlocked session.",
                        systemImage: "pause.circle"
                    )
                    Text(
                        "On some Macs this becomes available only after the first normal lock and unlock while Recall is running."
                    )
                    .foregroundStyle(.secondary)
                } else if let offer = controller.status.offer {
                    MeetingOfferActions(
                        offer: offer,
                        never: { controller.neverAsk(for: offer) },
                        answer: { controller.respond(to: offer, accept: $0) }
                    )
                } else if let caption {
                    Text(caption)
                }
                if let episode = controller.status.episode {
                    Button("Stop Meeting Notes") { controller.stop(episode) }
                }
                if let last = controller.status.previous {
                    Button("Review Last Meeting…") { review(last) }
                    Text(
                        "The most recent range is available until you quit, clear history or finish another meeting. Save your edits with Copy Notes."
                    )
                    .foregroundStyle(.secondary)
                }
                Text(
                    "Requires an active, unlocked recording and existing permissions. Review the transcript and add names in the Recall menu after the meeting."
                )
                .foregroundStyle(.secondary)
            } else {
                Text("Meeting detection requires macOS 14.2 or later.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MeetingOfferActions: View {
    let offer: MeetingOffer
    let never: () -> Void
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(offer.question, systemImage: "waveform")
                .font(.headline)
            Text(offer.explanation)
            HStack {
                Button("Skip") { answer(false) }
                    .help("Dismiss for this meeting. Normal recording continues.")
                if offer.isAnyCall {
                    Button("Not for \(offer.endpoint.displayName)") { never() }
                        .help("Recall no longer asks for this app. Change it in Settings.")
                }
                Spacer()
                Button(offer.acceptTitle) { answer(true) }
                    .buttonStyle(.borderedProminent)
                    .help("Use this meeting only. Stop anytime in the Recall menu.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class MeetingPrompt {
    private var visible: UUID?
    private var panel: NSPanel?

    func show(
        _ offer: MeetingOffer?,
        never: @escaping (MeetingOffer) -> Void,
        answer: @escaping (MeetingOffer, Bool) -> Void
    ) {
        guard visible != offer?.id else { return }
        dismiss()
        guard let offer, let frame = NSScreen.main?.visibleFrame else { return }
        let view = NSHostingView(
            rootView:
                MeetingOfferActions(
                    offer: offer,
                    never: { never(offer) },
                    answer: { answer(offer, $0) }
                )
                .padding(18).frame(width: min(352, frame.width - 24))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        )
        let size = view.fittingSize
        let rect = NSRect(
            x: frame.maxX - size.width - 14,
            y: frame.maxY - size.height - 12,
            width: size.width,
            height: size.height
        )
        let window = NSPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        window.title = "Recall meeting notes"
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.contentView = view
        window.hasShadow = true
        visible = offer.id
        panel = window
        window.orderFrontRegardless()
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        visible = nil
    }
}

private struct AnyCallSettings: View {
    let controller: MeetingController

    var body: some View {
        Picker(
            "Ask about any other call",
            selection: Binding(
                get: { controller.preferences[.other] ?? .off },
                set: { controller.set($0, for: .other) }
            )
        ) {
            Text("Off").tag(MeetingPreference.off)
            Text("Ask me").tag(MeetingPreference.ask)
        }
        Text(MeetingSettings.anyCallNote).foregroundStyle(.secondary)
        ForEach(controller.neverAsk.sorted { $0.value < $1.value }, id: \.key) { app in
            HStack {
                Text("Never asks for \(app.value)")
                Spacer()
                Button("Ask Again") { controller.askAgain(for: app.key) }
            }
        }
    }
}
