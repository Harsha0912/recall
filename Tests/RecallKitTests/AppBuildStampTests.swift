import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

struct AppBuildStampTests {
    private let revision = String(repeating: "0123456789abcdef", count: 2) + "01234567"
    private var info: [String: Any] {
        [
            "CFBundleShortVersionString": RecallVersion.current,
            "CFBundleVersion": RecallVersion.current,
        ]
    }

    @Test func ordinaryStampRequiresMatchingCompiledVersionAndSchema() throws {
        var fields = info
        #expect(AppBuildStamp(info: fields) == nil)
        fields["RecallRevision"] = revision
        #expect(AppBuildStamp(info: fields) == nil)
        for schema in [
            true, String(Schema.latestVersion), Double(Schema.latestVersion),
            Schema.latestVersion + 1,
        ] as [Any] {
            fields["RecallSchemaVersion"] = schema
            #expect(AppBuildStamp(info: fields) == nil)
        }
        fields["RecallSchemaVersion"] = Schema.latestVersion
        let stamp = try #require(AppBuildStamp(info: fields))
        #expect(stamp.revision == revision && !stamp.verificationOnly)
        #expect(stamp.suffix == " (01234567)")
        for (name, value) in [
            "RecallVerificationOnly": false, "RecallVerificationRevision": revision,
            "CFBundleShortVersionString": "other", "CFBundleVersion": "other",
        ] as [String: Any] {
            var conflict = fields
            conflict[name] = value
            #expect(AppBuildStamp(info: conflict) == nil)
        }
    }

    @Test func verificationRequiresAnExclusiveBooleanMarker() throws {
        var fields = info
        fields["RecallVerificationRevision"] = revision
        #expect(AppBuildStamp(info: fields) == nil)
        for marker in [false, 1, "true"] as [Any] {
            fields["RecallVerificationOnly"] = marker
            #expect(AppBuildStamp(info: fields) == nil)
        }
        fields["RecallVerificationOnly"] = true
        let stamp = try #require(AppBuildStamp(info: fields))
        #expect(stamp.revision == revision && stamp.verificationOnly)
        #expect(stamp.suffix == " (verification only, 01234567)")
        for key in [
            "RecallRevision", "RecallSchemaVersion", "RecallGoogleClientID",
            "RecallGoogleClientSecret",
        ] {
            fields[key] = revision
            #expect(AppBuildStamp(info: fields) == nil)
            fields[key] = nil
        }
        for invalid in [
            revision.uppercased(), String(revision.dropLast()), revision + "\n", revision + "extra",
            String(repeating: "g", count: 40),
        ] {
            fields["RecallVerificationRevision"] = invalid
            #expect(AppBuildStamp(info: fields) == nil)
        }
    }
}
