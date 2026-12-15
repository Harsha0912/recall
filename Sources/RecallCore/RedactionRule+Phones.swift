import Foundation

extension RedactionRule {
    private static let phoneGap = #"[\p{Zs}\u2011-]"#

    public static let phoneNumber = RedactionRule(
        name: "Phone number",
        label: "phone",
        regex: #"(?<![\w+])(?:\+\d{1,3}(?:"# + phoneGap + #"?\(\d{1,4}\))?(?:"# + phoneGap
            + #"?\d{1,4}){2,5}|(?:\(\d{3}\)"# + phoneGap + #"?|\d{3}"# + phoneGap + #")\d{3}"#
            + phoneGap + #"\d{4})(?!\w)"#,
        isSecret: { candidate in candidate.filter(\.isWholeNumber).count >= 8 }
    )
}
