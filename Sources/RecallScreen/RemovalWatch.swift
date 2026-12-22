import Darwin
import Dispatch
import Foundation

final class RemovalWatch: Sendable {
    private let source: any DispatchSourceFileSystemObject

    init?(_ url: URL, onRemoval: @escaping @Sendable () -> Void) {
        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.delete, .rename, .revoke],
            queue: .global(qos: .userInitiated)
        )
        source.setRegistrationHandler {
            if access(url.path, F_OK) != 0 { onRemoval() }
        }
        source.setEventHandler(handler: onRemoval)
        source.setCancelHandler { close(descriptor) }
        source.activate()
    }

    deinit {
        source.cancel()
    }
}
