import Foundation

package enum MessagesTitle {
    private static let phones = Redactor(rules: [
        RedactionRule(
            name: "Messages phone number",
            label: "phone",
            regex:
                #"(?<!\w)(?:(?:\+\h*)?\(?\d(?:[\h().\p{Pd}\p{Cf}]*\d){8,14}|\d{4}[\h\p{Cf}]?\d{4}|\d{3}[\h.\p{Pd}]\d{4})(?!\w)"#
        )
    ])

    package static func maskingPhones(in title: String, app: String, bundleID: String) -> String {
        guard
            bundleID == "com.apple.MobileSMS" || bundleID == "com.apple.iChat"
                || app == "Messages"
        else { return title }
        return phones.redact(title)
    }
}
