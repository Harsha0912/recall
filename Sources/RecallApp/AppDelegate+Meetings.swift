import AppKit
import AVFoundation
import RecallAudio
import RecallCore
import RecallKit
import RecallStorage

extension AppDelegate {
    private var meetingSessionOpen: Bool {
        guard !awayGate.isAway, !awayGate.stopsAudio, !controller.state.isAway,
            !controller.state.isAsleep, controller.state.openFailure == nil,
            controller.state.isDatabaseOpen, databaseWatch?.isStillThere() == true
        else { return false }
        return lifecycleCoordinator.confirmedSession
    }

    static func usesMeetingPreferences(verification: Bool, hooks: Bool) -> Bool {
        !verification && !hooks
    }

    var meetingPreferencesEnabled: Bool {
        Self.usesMeetingPreferences(
            verification: VerificationLaunch.marked,
            hooks: ProcessInfo.processInfo.environment[TestHooks.environmentKey] == "1"
        )
    }

    private var meetingDetectionAvailable: Bool {
        guard #available(macOS 14.2, *), meetingPreferencesEnabled,
            controller.state.phase == .recording, !controller.state.control.paused,
            !controller.state.control.callMode, lifecycleCoordinator.running,
            statusItem.audio != nil, context != nil
        else { return false }
        return meetingSessionOpen
    }

    func makeMeetingController() -> MeetingController {
        let defaults = meetingPreferencesEnabled ? UserDefaults.standard : nil
        let prefix = "meetingNotesPreference."
        var preferences: [MeetingApp: MeetingPreference] = [:]
        if let defaults {
            for app in MeetingApp.allCases {
                if let saved = defaults.string(forKey: prefix + app.rawValue) {
                    preferences[app] = MeetingPreference(rawValue: saved)
                }
            }
        }
        let monitor = MeetingController(
            preferences: preferences,
            eligible: { [weak self] in self?.meetingDetectionAvailable == true },
            micAvailable: { [weak self] in
                guard let self, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                else { return false }
                return AudioCapture(controller.state).recording.contains(.mic)
            },
            access: { [weak self] in
                guard let context = self?.context else { return { nil } }
                return { MeetingAccess(context) }
            },
            save: { app, value in defaults?.set(value.rawValue, forKey: prefix + app.rawValue) },
            addsSound: { [weak self] endpoint in
                guard let context = self?.context, CGPreflightScreenCaptureAccess() else {
                    return false
                }
                return MeetingAccess.soundSource(of: endpoint, in: context) != nil
            },
            renew: { [weak self] endpoint, continuing in
                guard let self, let context, let audio = statusItem.audio,
                    meetingDetectionAvailable, CGPreflightScreenCaptureAccess(),
                    let bundleID = MeetingAccess.soundSource(of: endpoint, in: context)
                else { return false }
                return audio.updateMeetingAudio(
                    bundleID: bundleID,
                    pid: endpoint.pid,
                    continuing: continuing
                )
            },
            endAudio: { [weak self] in self?.statusItem.audio?.endMeetingAudio() },
            finishAudio: { [weak self] report in
                guard let audio = self?.statusItem.audio else {
                    report(false)
                    return {}
                }
                return audio.finishMeetingAudio(report: report)
            },
            finishMicrophone: { [weak self] start, end, report in
                guard let self, let audio = statusItem.audio, let context else {
                    report(false)
                    return {}
                }
                let database = context.database
                let wait = Task.detached(priority: .utility) {
                    report(await audio.writesMicrophone(from: start, until: end, in: database))
                }
                return { wait.cancel() }
            },
            microphoneGap: { [weak self] in self?.statusItem.audio?.openMicrophoneGap }
        )
        monitor.onStatus = { [weak self, weak monitor] status in
            guard let self else { return }
            statusItem.updateMeeting(status)
            meetingPrompt.show(status.offer) { [weak monitor] offer, accept in
                monitor?.respond(to: offer, accept: accept)
            }
        }
        return monitor
    }

    func interruptMeetings(forget: Bool = false, notesFrom: Date? = nil, savesNotes: Bool = true) {
        meetings.suspend(forget: forget)
        meetingPrompt.dismiss()
        guard forget else {
            meetingNotes.close()
            return
        }
        meetingNotes.closeForDeletion(from: notesFrom, saves: savesNotes)
        controller.update { $0.savedMeetings = [] }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.readSavedMeetings()
        }
    }

    func wireMeetingNotes() {
        meetingNotes.listChanged = { [weak self] in self?.readSavedMeetings() }
        meetingNotes.reopen = { [weak self] in self?.showMeeting($0) }
        statusItem.onOpen = { [weak self] in self?.readSavedMeetings() }
    }

    func readSavedMeetings() {
        guard let database = context?.database else { return }
        savedMeetingsRead?.cancel()
        savedMeetingsRead = Task {
            let read = Task.detached(priority: .userInitiated) {
                try database.meetingNotes.newest(limit: 1_000)
            }
            guard let saved = try? await read.value, !Task.isCancelled,
                context?.database === database, saved != controller.state.savedMeetings
            else { return }
            controller.update { $0.savedMeetings = saved }
        }
    }

    func openSavedMeeting(_ id: String) {
        guard let database = context?.database else { return }
        if let waiting = meetingNotes.keeper.waitingNote(where: { $0.id == id }) {
            showMeeting(waiting)
            return
        }
        Task {
            let read = Task.detached { try database.meetingNotes.note(id: id) }
            let found = await read.result
            guard context?.database === database else { return }
            switch found {
            case .success(let note?): showMeeting(note)
            case .success(nil): readSavedMeetings()
            case .failure: sayNotesAreUnreadable()
            }
        }
    }

    private func showMeeting(_ note: MeetingNote) {
        guard let app = MeetingApp(rawValue: note.app) else { return }
        showMeeting(
            app: app,
            start: note.start,
            end: note.end,
            noticed: note.content.noticed,
            microphoneOnly: note.content.microphoneOnly,
            soundLost: note.content.soundLost,
            soundCameLate: false,
            note: note,
            isIncomplete: { note.content.incomplete }
        )
    }

    private func sayNotesAreUnreadable() {
        RunLoopCall.soon { MainActor.assumeIsolated { DeleteDialogs.showUnreadableNotes() } }
    }

    func reviewMeeting(_ review: MeetingReview) {
        guard let database = context?.database, meetings.status.previous == review else { return }
        let waiting = meetingNotes.keeper.waitingNote {
            $0.app == review.app.rawValue && $0.start == review.start && $0.end == review.end
        }
        Task {
            var saved = waiting
            if saved == nil {
                let read = Task.detached {
                    try database.meetingNotes.note(
                        app: review.app.rawValue,
                        start: review.start,
                        end: review.end
                    )
                }
                do {
                    saved = try await read.value
                } catch {
                    sayNotesAreUnreadable()
                    return
                }
            }
            guard context?.database === database, meetings.status.previous == review else { return }
            showMeeting(
                app: review.app,
                start: review.start,
                end: review.end,
                noticed: review.noticed,
                microphoneOnly: review.microphoneOnly,
                soundLost: review.soundLost,
                soundCameLate: review.soundCameLate,
                note: saved,
                isIncomplete: { [weak self] in
                    self?.meetings.incompleteReviews.contains(review.id) ?? true
                }
            )
        }
    }

    private func showMeeting(
        app: MeetingApp,
        start: Date,
        end: Date,
        noticed: Date?,
        microphoneOnly: Bool,
        soundLost: Bool,
        soundCameLate: Bool,
        note: MeetingNote?,
        isIncomplete: @escaping @MainActor () -> Bool
    ) {
        guard let context, meetingSessionOpen, canAccess(context),
            let original = try? TimelineLocalScreen.hidden(in: context)
        else { return }
        meetingNotes.show(
            context: context,
            start: start,
            end: end,
            noticed: noticed,
            app: app,
            microphoneOnly: microphoneOnly,
            soundLost: soundLost,
            soundCameLate: soundCameLate,
            note: note,
            isIncomplete: isIncomplete,
            canAccess: { [weak self] in
                guard let self, meetingSessionOpen, canAccess(context) else { return false }
                return (try? TimelineLocalScreen.hidden(in: context)) == original
            }
        )
    }
}
