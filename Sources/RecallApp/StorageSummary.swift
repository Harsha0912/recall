import SwiftUI

struct StorageSummary: View {
    static let cleanupMessage =
        "Recall couldn’t finish deleting old history because this disk is full. Free up some space. Recall tries again within 6 hours, or when you reopen it."

    let measure: @Sendable () async throws -> StorageSnapshot
    var limitNote: String?
    var cleanupNeedsSpace = false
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
            if cleanupNeedsSpace { warning(Self.cleanupMessage) }
            if let limitNote {
                Text(limitNote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let snapshot {
                LabeledContent("Database and backups", value: size(snapshot.database))
                LabeledContent("Video", value: size(snapshot.video))
                LabeledContent("Audio", value: size(snapshot.audio))
                LabeledContent(
                    "Available on this disk",
                    value: snapshot.available.map(size) ?? "Unknown"
                )
                if snapshot.lowSpace {
                    warning("Low disk space. Free up space on this disk to keep recording.")
                }
            } else if loading {
                Text("Checking storage…").foregroundStyle(.secondary)
            } else {
                Text("Couldn’t measure storage. Try refreshing.").foregroundStyle(.secondary)
            }
        }
        .task(id: request, priority: .utility) {
            let result = try? await measure()
            guard !Task.isCancelled else { return }
            snapshot = result
            loading = false
        }
    }

    private func warning(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
