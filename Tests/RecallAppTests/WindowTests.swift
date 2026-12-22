import Darwin
import Foundation
import Testing

private let isVirtualMac: Bool = {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value == 1
}()

extension Trait where Self == ConditionTrait {
    static var opensAWindow: Self {
        .enabled(
            if: isVirtualMac && ProcessInfo.processInfo.environment["RECALL_WINDOW_TESTS"] != "0",
            "Opens a window, so it runs only on a virtual Mac"
        )
    }
}
