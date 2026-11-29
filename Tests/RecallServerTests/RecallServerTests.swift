import RecallServer
import Testing

@Test func serverOnlyListensOnThisMac() {
    #expect(RecallServer.bindAddress == "127.0.0.1")
}
