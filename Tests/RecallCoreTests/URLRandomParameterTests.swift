import Testing

@testable import RecallCore

private let redactor = Redactor()
private let googleSignIn =
    "https://accounts.google.com/v3/signin/identifier?continue=https%3A%2F%2Fmail.google.com"
    + "%2Fmail%2F&ifkv=AcMMx-c1Fp8V2xR9oKq3T7mLzQwErTy&flowName=GlifWebSignIn"
    + "&flowEntry=ServiceLogin&dsh=S-1287341234%3A1702653322123456"
    + "&TL=AMbiOOxK3y9eF2zPq7LmW1vB8nR4tC6hJ0aDs5gUiYoX"

@Test func googleSignInTokensAreMaskedAndTheRestStays() {
    let expected =
        "https://accounts.google.com/v3/signin/identifier?continue=https%3A%2F%2Fmail.google.com"
        + "%2Fmail%2F&ifkv=[REDACTED:token]&flowName=GlifWebSignIn"
        + "&flowEntry=ServiceLogin&dsh=S-1287341234%3A1702653322123456&TL=[REDACTED:token]"

    #expect(redactor.redactURL(googleSignIn) == expected)
    #expect(redactor.redact(googleSignIn) == expected)
    #expect(redactor.redact("Sign in at \(googleSignIn) now") == "Sign in at \(expected) now")
}

@Test(arguments: [
    "https://app.example/cb?state=Xk9pL2mQ7vR4tW8yZ3bN6cF1&scope=email",
    "https://app.example/cb#session_state=Xk9pL2mQ7vR4tW8yZ3bN6cF1",
    "https://app.example/x;jsessionid=Xk9pL2mQ7vR4tW8yZ3bN6cF1",
    "https://app.example/cb?nonce=Xk9pL2mQ7vR4tW8%2ByZ3bN6cF1abcDEF",
    "https://accounts.example/auth?access=ya29.Xk9pL2mQ7vR4tW8yZ3bN6cF1&x=1",
    "https://accounts.google.com/signin?continue=https%3A%2F%2Fapp.example%2Fcb%3Fstate%3D"
        + "Xk9pL2mQ7vR4tW8yZ3bN6cF1",
])
func randomURLParameterValuesAreMasked(url: String) {
    #expect(!redactor.redactURL(url).contains("Xk9pL2mQ7vR4tW8"), "\(url)")
}

@Test(arguments: [
    "https://www.google.com/search?q=swift+6.2+concurrency+sendable+error",
    "https://www.google.com/search?q=how+to+cook+pasta+in+2024",
    "https://accounts.google.com/signin?continue=https%3A%2F%2Fmail.google.com%2Fmail%2Fu%2F0%2F",
    "https://accounts.google.com/signin?dsh=S-1287341234:1702653322123456",
    "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
    "https://app.example/doc?id=550e8400-e29b-41d4-a716-446655440000",
    "https://app.example/?flowName=GlifWebSignInWithPasskeyFlow",
])
func urlParametersThatAreNotRandomStay(url: String) {
    #expect(redactor.redactURL(url) == url)
}

@Test func aMaskedURLParameterStaysMaskedWhenRedactedAgain() {
    let once = redactor.redactURL(googleSignIn)
    #expect(redactor.redactURL(once) == once)
}

@Test func randomParameterMaskDoesNotExposeTheNextLineOfAWrappedKey() {
    let head = "s" + "k-proj4Tg7Wq2Lm9Xc5Rb8Nv"
    let tail = "Hq4Lw8Zr2Tn6Vb"
    let input = "https://app.example/cb?state=\(head)\n\(tail)\nDone"
    let expected = "https://app.example/cb?state=[REDACTED:api-key]\nDone"

    #expect(redactor.redact(input) == expected)
    #expect(redactor.redactURL(input) == expected)
}
