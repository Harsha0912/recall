import SwiftUI

struct StorageSummary: View {
    let measure: @Sendable () async throws -> StorageSnapshot
<<<<<<< b3e606c031bae153bd5869e192875c83ee7c7e83
    var limitNote: String?
=======
    var mark: SettingsMark?
>>>>>>> 30521597a481546981e8e71335b78e284aeaccd9
    @State private var snapshot: StorageSnapshot?
    @State private var loading = true
    @State private var request = UUID()

    var body: some View {
        Section {
            HStack {
                Text("Database and media").fontWeight(.semibold)
                Spacer()
                if let snapshot {
                    Text(size(snapshot.total)).fontWeight(.semibold)
                }
                Button("Refresh") {
                    loading = true
                    request = UUID()
                }
                .disabled(loading)
            }
            .marked(.storageSizes, mark)
            if let snapshot {
                LabeledContent("Database and backups", value: size(snapshot.database))
                LabeledContent("Video", value: size(snapshot.video))
                LabeledContent("Audio", value: size(snapshot.audio))
                LabeledContent(
                    "Available on this disk",
                    value: snapshot.available.map(size) ?? "Unknown"
                )
                if snapshot.lowSpace {
                    Label {
                        Text("Low disk space. Free up space on this disk to keep recording.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            } else if loading {
                Text("Checking storage…").foregroundStyle(.secondary)
            } else {
                Text("Couldn’t measure storage. Try refreshing.").foregroundStyle(.secondary)
            }
        } footer: {
            if let limitNote { SettingsNote(limitNote) }
        }
        .task(id: request, priority: .utility) {
            let result = try? await measure()
            guard !Task.isCancelled else { return }
            snapshot = result
            loading = false
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
