import SwiftUI

struct ViewerSettings: View {
    let model: SettingsModel
    let back: () -> Void

    var body: some View {
        SettingsView(model: model, back: back)
    }
}
