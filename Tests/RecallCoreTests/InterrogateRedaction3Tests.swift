import Foundation
import Testing

@testable import RecallCore

/// Quoted passwords with spaces are valid shell for `curl -u` and
/// `mysql -p`, but both rules stop at the first space.
struct InterrogateQuotedCommandPasswordTests {
    @Test func curlQuotedUserPasswordWithSpaceIsFullyMasked() {
        let result = Redactor().redact("curl -u 'admin:correct horse' https://api.example.com")
        #expect(!result.contains("horse"))
        #expect(result.hasSuffix(" https://api.example.com"))
    }

    @Test func mysqlQuotedPasswordWithSpaceIsFullyMasked() {
        let result = Redactor().redact("mysql -u root -p\"correct horse\" shop")
        #expect(!result.contains("horse"))
        #expect(result.hasSuffix(" shop"))
    }
}
