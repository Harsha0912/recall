import Foundation

public func errorNumber(_ error: any Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code)"
}
