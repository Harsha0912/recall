import Foundation

let done = DispatchSemaphore(value: 0)
var said = "nothing"
let settings = URLSessionConfiguration.ephemeral
settings.timeoutIntervalForRequest = 15
URLSession(configuration: settings).dataTask(with: URL(string: CommandLine.arguments[1])!) { _, answer, error in
    said = (answer as? HTTPURLResponse).map { String($0.statusCode) } ?? "\(error?.localizedDescription ?? "no answer")"
    done.signal()
}.resume()
done.wait()
print(said)
