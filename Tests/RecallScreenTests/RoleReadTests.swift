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
    #expect(AXElementNode.judgeRole(field) { .missing } == (AccessibilityRole.textField, false))
    #expect(AXElementNode.judgeRole(field) { .failed }.isSecure)
    #expect(AXElementNode.judgeRole(field) { secure }.isSecure)
    #expect(AXElementNode.judgeRole(secure) { .missing }.isSecure)
    #expect(AXElementNode.judgeRole(.failed) { .missing } == (nil, true))
    #expect(AXElementNode.judgeRole(.missing) { .missing } == (nil, false))
}
