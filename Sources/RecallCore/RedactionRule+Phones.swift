import Foundation

extension RedactionRule {
    public static let phoneNumber = RedactionRule(
        name: "Phone number",
        label: "phone",
        regex: #"(?<![\w+])(?:\+\d{1,3}(?:[ -]?\(\d{1,4}\))?(?:[ -]?\d{1,4}){2,5}"#
            + #"|(?:\(\d{3}\)[ -]?|\d{3}[ -])\d{3}[ -]\d{4})(?!\w)"#,
        isSecret: { candidate in (8...15).contains(candidate.filter(\.isWholeNumber).count) }
    )
}
