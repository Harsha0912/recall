import SwiftUI

enum PrivacyPolicy {
    static let title = "Privacy Policy"
    static let address = "https://recall-memory.com/privacy"

    static var page: URL? { URL(string: address) }
}

struct PrivacyPolicyLink: View {
    var body: some View {
        if let page = PrivacyPolicy.page { Link(PrivacyPolicy.title, destination: page) }
    }
}
