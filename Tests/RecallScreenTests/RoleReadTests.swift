import ApplicationServices
import Testing

@testable import RecallScreen

private func errorValue(_ error: AXError) -> AnyObject {
    var error = error
    return AXValueCreate(.axError, &error).map { $0 as AnyObject } ?? ("" as NSString)
}

@Test func aBatchedReadMapsTextAndErrorsLikeASingleRead() {
    #expect(AXElementNode.attributeRead("AXButton" as NSString) == .value("AXButton"))
    #expect(AXElementNode.attributeRead(errorValue(.noValue)) == .missing)
    #expect(AXElementNode.attributeRead(errorValue(.attributeUnsupported)) == .missing)
    #expect(AXElementNode.attributeRead(errorValue(.cannotComplete)) == .failed)
    #expect(AXElementNode.attributeRead(NSNumber(value: 1)) == .missing)
}

@Test func aRoleCountsAsSecureWhenEitherReadFailsOrSaysSecure() {
    let secure = AttributeRead.value(AccessibilityRole.secureTextField)
    let field = AttributeRead.value(AccessibilityRole.textField)
    let plain = AXElementNode.judgeRole(field) { .missing }
    #expect(plain.role == AccessibilityRole.textField)
    #expect(!plain.isSecure)
    let unanswered = AXElementNode.judgeRole(field) { .failed }
    #expect(unanswered.role == nil)
    #expect(unanswered.isSecure)
    #expect(AXElementNode.judgeRole(field) { secure }.isSecure)
    #expect(AXElementNode.judgeRole(secure) { .missing }.isSecure)
    let failed = AXElementNode.judgeRole(.failed) { .missing }
    #expect(failed.role == nil)
    #expect(failed.isSecure)
    #expect(!AXElementNode.judgeRole(.missing) { .missing }.isSecure)
}

@Test func aBatchedChildrenReadFailsClosedLikeASingleRead() {
    #expect(AXElementNode.children(from: errorValue(.cannotComplete)) == nil)
    #expect(AXElementNode.children(from: errorValue(.noValue))?.isEmpty == true)
    #expect(AXElementNode.children(from: errorValue(.attributeUnsupported))?.isEmpty == true)
    #expect(AXElementNode.children(from: NSNull())?.isEmpty == true)
    #expect(AXElementNode.children(from: [] as NSArray)?.isEmpty == true)
    let one = [AXUIElementCreateApplication(getpid())] as NSArray
    #expect(AXElementNode.children(from: one)?.count == 1)
}
