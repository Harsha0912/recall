import Foundation

final class PrivateTitleMemo: @unchecked Sendable {
    static let shared = PrivateTitleMemo()
    static let capacity = 4_096

    private let lock = NSLock()
    private var markers: [String] = []
    private var answers: [String: Bool] = [:]

    func answer(title: String, markers: [String], compute: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if markers != self.markers || answers.count >= Self.capacity {
            self.markers = markers
            answers = [:]
        }
        if let known = answers[title] {
            return known
        }
        let answer = compute()
        answers[title] = answer
        return answer
    }
}
