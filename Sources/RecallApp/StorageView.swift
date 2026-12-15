import RecallKit
import SwiftUI

struct StorageView: View {
    let model: StorageModel
    let state: MenuState
    let act: @MainActor (MenuAction) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Storage")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                if let overview = model.overview {
                    usage(overview)
                    keeps(overview)
                } else if model.failed {
                    Text("Recall couldn’t measure its storage.").foregroundStyle(.secondary)
                } else if state.isDatabaseOpen {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Recall’s history isn’t open yet.").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Open data folder") { act(.openDataFolder) }
                    Spacer()
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: state.isDatabaseOpen) { model.refresh() }
    }

    private func usage(_ overview: StorageOverview) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text(overview.summary)
                if let budget = overview.budget {
                    ProgressView(
                        value: Double(min(overview.usage.sizes.total, budget)),
                        total: Double(budget)
                    )
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(overview.parts) { part in
                        GridRow {
                            Text(part.name)
                            Text(Bytes.text(part.bytes))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let warning = overview.lowDiskWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("On this Mac", systemImage: "internaldrive")
        }
    }

    private func keeps(_ overview: StorageOverview) -> some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(overview.keeps) { keep in
                    GridRow {
                        Text(keep.kind)
                        Text(keep.days).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("How long Recall keeps", systemImage: "clock.arrow.circlepath")
        }
    }
}
