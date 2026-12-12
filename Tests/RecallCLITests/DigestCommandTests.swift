import Foundation
import RecallKit
import Testing

@testable import RecallCLI

@Test func digestIsACommandThatTakesADayAndForce() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(names.contains("digest"))

    let command = try DigestCommand.parse(["--day", "2026-12-11", "--force"])
    #expect(command.day == "2026-12-11")
    #expect(command.force)
    #expect(try DigestCommand.parse([]).day == nil)
}

@Test(arguments: ["yesterday", "2026-02-30", "../../etc"])
func digestRefusesADayThatIsNotADay(day: String) {
    #expect(throws: (any Error).self) { try DigestCommand.parse(["--day", day]) }
}

@Test func todayAndLaterNeedForce() throws {
    let now = Date()
    let today = DigestDay.name(of: now)
    let tomorrow = DigestDay.name(of: now.addingTimeInterval(86_400 * 2))
    let earlier = DigestDay.name(of: now.addingTimeInterval(-86_400 * 2))

    #expect(DigestCommand.refusal(day: today, force: false, now: now) == .dayNotOver(today))
    #expect(DigestCommand.refusal(day: tomorrow, force: false, now: now) == .dayNotOver(tomorrow))
    #expect(DigestCommand.refusal(day: today, force: true, now: now) == nil)
    #expect(DigestCommand.refusal(day: earlier, force: false, now: now) == nil)
    #expect(try DigestCommand.parse(["--show", "--day", earlier]).show)
}
