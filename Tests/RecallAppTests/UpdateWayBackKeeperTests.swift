import Foundation
import RecallKit
import RecallStorage
import Testing
import os

@testable import RecallApp

private struct NoSpace: Error {}

@MainActor
@Suite struct UpdateWayBackKeeperTests {
    @Test func waitsForTheCopyAndThenLetsTheUpdateGo() async {
        let saves = OSAllocatedUnfairLock(initialState: 0)
        let keeper = UpdateWayBackKeeper { _ in
            saves.withLock { $0 += 1 }
            return Data([1])
        }
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
            #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
        }
        #expect(keeper.wait(hadLibrary: true) == nil)
        #expect(keeper.code == Data([1]))
        #expect(saves.withLock { $0 } == 1)
    }

    @Test func aFailedCopyHoldsTheUpdateAndTriesAgainAfterAMinute() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let full = OSAllocatedUnfairLock(initialState: true)
        let keeper = UpdateWayBackKeeper(clock: { now }) { _ in
            if full.withLock({ $0 }) { throw NoSpace() }
            return Data([1])
        }
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            _ = keeper.wait(hadLibrary: true)
        }
        #expect(keeper.wait(hadLibrary: true) == .noWayBack)
        full.withLock { $0 = false }
        now += 61
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
        }
        #expect(keeper.wait(hadLibrary: true) == nil)
    }

    @Test func aCopyThatIsGoneIsMadeAgain() async {
        var kept = true
        let keeper = UpdateWayBackKeeper(stillKept: { kept }) { _ in Data([1]) }
        await withCheckedContinuation { done in
            keeper.changed = { done.resume() }
            _ = keeper.wait(hadLibrary: true)
        }
        #expect(keeper.wait(hadLibrary: true) == nil)
        kept = false
        keeper.changed = {}
        #expect(keeper.wait(hadLibrary: true) == .savingWayBack)
    }

    @Test func aKeychainFailureIsToldApartFromABrokenLibrary() {
        var state = MenuState()
        state.openFailure = "\(StorageError.keychain(status: -128))"
        #expect(state.keychainBlocked)
        state.openFailure = "\(StorageError.wrongKey)"
        #expect(!state.keychainBlocked)
        state.openFailure = nil
        #expect(!state.keychainBlocked)
    }
}
