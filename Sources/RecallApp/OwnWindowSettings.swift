import RecallCore
import SwiftUI

struct OwnWindowSettings: View {
    let choice: OwnWindowRecording
    let choose: (OwnWindowRecording) -> Void

    var body: some View {
        Section {
            Picker(
                OwnWindowRecording.settingsTitle,
                selection: Binding(get: { choice }, set: { if $0 != choice { choose($0) } })
            ) {
                ForEach(OwnWindowRecording.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("recall.settings.ownWindows")
            Text(OwnWindowRecording.settingsNote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
