import Darwin
import Foundation
import RecallKit
import Security
import os

enum FunnelProblem: Error {
    case unavailable, offline, permission, occupied, changed, differentHost

    var message: String {
        switch self {
        case .differentHost: "This Mac’s Tailscale address changed. Stop and pair again."
        case .unavailable: "Install the signed Tailscale app in Applications, then retry."
        case .offline: "Waiting for Tailscale. Connect this Mac to your tailnet."
        case .permission: "Enable HTTPS and Funnel on port 8443 in Tailscale, then retry."
        case .occupied: "Port 8443 is in use. Stop the previous connector before retrying."
        case .changed: "The Tailscale route could not be verified. Check Tailscale and retry."
        }
    }
}

struct FunnelServer: Equatable, Sendable {
    let host: String
    var authority: String { "\(host):8443" }
    var url: String { "https://\(authority)/mcp" }

    init?(_ host: String) {
        guard
            host.wholeMatch(
                of:
                    #/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.ts\.net/#
            ) != nil
        else { return nil }
        self.host = host
    }
}

struct FunnelAddress: Equatable, Sendable {
    private let server: FunnelServer
    let target: String
    var host: String { server.host }
    var authority: String { server.authority }
    var url: String { server.url }

    init(status: Data, port: UInt16) throws {
        guard port >= 1024 else { throw FunnelProblem.changed }
        server = try Self.checkedServer(status)
        target = "http://127.0.0.1:\(port)"
    }

    static func checkedHost(_ status: Data) throws -> String {
        try checkedServer(status).host
    }

    private static func checkedServer(_ status: Data) throws -> FunnelServer {
        guard let info = try JSONSerialization.jsonObject(with: status) as? [String: Any],
            info["BackendState"] as? String == "Running",
            let node = info["Self"] as? [String: Any], node["Online"] as? Bool == true,
            node["Expired"] as? Bool != true, var name = node["DNSName"] as? String
        else { throw FunnelProblem.offline }
        if name.hasSuffix(".") { name.removeLast() }
        let capabilities = (node["CapMap"] as? [String: Any])?.keys.map { $0 } ?? []
        let all = Set(capabilities + (node["Capabilities"] as? [String] ?? []))
        let prefix = "https://tailscale.com/cap/funnel-ports?ports="
        guard let server = FunnelServer(name),
            (info["CertDomains"] as? [String])?.contains(name) == true,
            all.isSuperset(of: ["https", "funnel"]),
            all.contains(where: {
                $0.hasPrefix(prefix)
                    && $0.dropFirst(prefix.count).split(separator: ",").contains("8443")
            })
        else { throw FunnelProblem.permission }
        return server
    }
}

struct FunnelMap: Decodable, Sendable {
    struct Port: Decodable { let HTTPS: Bool? }
    struct Proxy: Decodable { let Proxy: String? }
    struct Site: Decodable { let Handlers: [String: Proxy]? }

    let TCP: [String: Port]?
    let Web: [String: Site]?
    let AllowFunnel: [String: Bool]?
    let Foreground: [String: FunnelMap]?
    let Services: [String: FunnelMap]?

    private var occupied: Bool {
        TCP?["8443"] != nil || Web?.keys.contains(where: { $0.hasSuffix(":8443") }) == true
            || AllowFunnel?.keys.contains(where: { $0.hasSuffix(":8443") }) == true
    }

    var free: Bool {
        !occupied && Foreground?.values.allSatisfy(\.free) != false
            && Services?.values.allSatisfy(\.free) != false
    }

    func forwards(to address: FunnelAddress) -> Bool {
        if let Web {
            for site in Web.values {
                if site.Handlers?.values.contains(where: { handler in
                    guard let url = handler.Proxy else { return false }
                    return url == address.target || url.hasPrefix(address.target + "/")
                }) == true {
                    return true
                }
            }
        }
        return Foreground?.values.contains { $0.forwards(to: address) } == true
            || Services?.values.contains { $0.forwards(to: address) } == true
    }

    func owner(of address: FunnelAddress) -> String? {
        guard !occupied, Services?.values.allSatisfy(\.free) != false, let Foreground else {
            return nil
        }
        let matches = Foreground.filter { !$0.value.free }
        guard matches.count == 1, let (session, rule) = matches.first, !session.isEmpty,
            rule.TCP?.count == 1, rule.TCP?["8443"]?.HTTPS == true,
            rule.AllowFunnel == [address.authority: true], rule.Web?.count == 1,
            let handlers = rule.Web?[address.authority]?.Handlers, handlers.count == 1,
            let proxy = handlers["/"]?.Proxy,
            proxy == address.target || proxy == address.target + "/"
        else { return nil }
        return session
    }
}

protocol FunnelLifetime: AnyObject, Sendable {
    var running: Bool { get }
    func close()
}

struct FunnelDriver: Sendable {
    var status: @Sendable () async throws -> Data
    var routes: @Sendable () async throws -> FunnelMap
    var launch: @MainActor @Sendable (UInt16) throws -> any FunnelLifetime
    var retry: Duration = .seconds(30)
    var check: Duration = .seconds(45)
    var startup: Duration = .milliseconds(400)
    var shutdown: Duration = .milliseconds(150)
    var endLeftover: @Sendable () async -> Void = {}
}

@MainActor
final class RemoteFunnel {
    private let driver: FunnelDriver
    private var watcher: Task<Void, Never>?
    private var lifetime: (any FunnelLifetime)?
    private var published: FunnelAddress?
    private var expectedHost: String?
    private(set) var host: String?

    init(expectedHost: String? = nil, driver: FunnelDriver) {
        self.expectedHost = expectedHost
        self.driver = driver
    }

    static func proposedHost() async throws -> String {
        try await FunnelAddress.checkedHost(FunnelDriver.currentStatus())
    }

    func start(port: UInt16, changed: @escaping @MainActor (String) -> Void) {
        guard watcher == nil, lifetime == nil else { return }
        watcher = Task {
            while !Task.isCancelled {
                do {
                    let address = try FunnelAddress(status: await driver.status(), port: port)
                    guard expectedHost == nil || expectedHost == address.host else {
                        throw FunnelProblem.differentHost
                    }
                    expectedHost = address.host
                    await driver.endLeftover()
                    guard try await driver.routes().free else { throw FunnelProblem.occupied }
                    try Task.checkCancellation()
                    let process = try driver.launch(port)
                    published = address
                    lifetime = process
                    let session = try await confirm(address, process)
                    guard try await FunnelAddress.checkedHost(driver.status()) == address.host
                    else { throw FunnelProblem.differentHost }
                    try Task.checkCancellation()
                    guard process.running else { throw FunnelProblem.changed }
                    host = address.host
                    changed(address.url)
                    while process.running {
                        try await Task.sleep(for: driver.check)
                        guard try await FunnelAddress.checkedHost(driver.status()) == address.host
                        else { throw FunnelProblem.differentHost }
                        guard process.running,
                            try await driver.routes().owner(of: address) == session
                        else { break }
                    }
                    throw FunnelProblem.changed
                } catch {
                    host = nil
                    lifetime?.close()
                    if Task.isCancelled { return }
                    changed((error as? FunnelProblem ?? .changed).message)
                    if !(await remove()) {
                        changed("Access blocked. Check Tailscale to confirm the link was removed.")
                    }
                }
                try? await Task.sleep(for: driver.retry)
                while !Task.isCancelled && lifetime != nil {
                    if await remove() { break }
                    try? await Task.sleep(for: driver.retry)
                }
            }
        }
    }

    private func confirm(_ address: FunnelAddress, _ process: any FunnelLifetime) async throws
        -> String
    {
        for _ in 0..<30 {
            try Task.checkCancellation()
            guard process.running else { break }
            if let id = try await driver.routes().owner(of: address), process.running { return id }
            try await Task.sleep(for: driver.startup)
        }
        throw FunnelProblem.changed
    }

    func stop() async -> Bool {
        host = nil
        watcher?.cancel()
        lifetime?.close()
        await watcher?.value
        watcher = nil
        return await remove()
    }

    private func remove() async -> Bool {
        guard let lifetime else { return true }
        lifetime.close()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        for _ in 0..<35 {
            guard ContinuousClock.now < deadline else { return false }
            if !lifetime.running {
                await driver.endLeftover()
                guard let map = try? await driver.routes(), let published else { return false }
                if !map.forwards(to: published) {
                    self.published = nil
                    self.lifetime = nil
                    return true
                }
            }
            do { try await Task.sleep(for: driver.shutdown) } catch { return false }
        }
        return false
    }
}

private final class FunnelWorker: FunnelLifetime {
    private let process = Process()
    private let pipe = Pipe()
    var running: Bool { process.isRunning }

    init(port: UInt16, record: URL) throws {
        guard let binary = Bundle.main.executableURL else { throw FunnelProblem.unavailable }
        process.executableURL = binary
        process.arguments = [FunnelDriver.flag, String(getpid()), String(port)]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = FunnelDriver.environment.merging(
            [FunnelDriver.recordKey: record.path]
        ) { $1 }
        try process.run()
    }

    func close() { try? pipe.fileHandleForWriting.close() }
    deinit { close() }
}

extension FunnelDriver {
    fileprivate static let flag = "--remote-mcp-link"
    fileprivate static let recordKey = "RECALL_REMOTE_LINK_RECORD"
    private static let cli = URL(
        fileURLWithPath: "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    )
    fileprivate static let environment = [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TAILSCALE_BE_CLI": "1", "HOME": NSHomeDirectory(),
    ]

    static func live(in directory: URL) -> FunnelDriver {
        let record = RemoteLinkLeftover.file(in: directory)
        return FunnelDriver(
            status: { try await currentStatus() },
            routes: {
                let data = try await inspect(["serve", "status", "--json"])
                return try JSONDecoder().decode(FunnelMap.self, from: data)
            },
            launch: { try FunnelWorker(port: $0, record: record) },
            endLeftover: { await endLeftover(in: directory) }
        )
    }

    static func currentStatus() async throws -> Data {
        try await inspect(["status", "--peers=false", "--json"])
    }

    private static func leftover(_ record: URL) -> RemoteLinkLeftover {
        RemoteLinkLeftover(file: record, program: cli.path)
    }

    static func endLeftover(in directory: URL) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let outcome = leftover(RemoteLinkLeftover.file(in: directory)).end()
                if outcome != .nothing {
                    Logger(subsystem: "io.github.harsha0912.recall", category: "remote")
                        .log("link left behind: \(String(describing: outcome), privacy: .public)")
                }
                continuation.resume()
            }
        }
    }

    private static func tool(_ arguments: [String]) throws -> Process {
        var code: SecStaticCode?
        var rule: SecRequirement?
        let requirement =
            #"anchor apple generic and certificate leaf[subject.OU] = "W5364U7YZB" and (identifier "io.tailscale.ipn.macsys" or identifier "io.tailscale.ipn.macos")"#
        guard SecStaticCodeCreateWithPath(cli as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,
            let rule, SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess
        else { throw FunnelProblem.unavailable }
        let process = Process()
        process.executableURL = cli
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    private static func inspect(_ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let child = try tool(arguments)
                    let output = Pipe()
                    child.standardOutput = output
                    try child.run()
                    defer { terminate(child) }
                    var bytes = Data()
                    var descriptor = pollfd(
                        fd: output.fileHandleForReading.fileDescriptor,
                        events: Int16(POLLIN),
                        revents: 0
                    )
                    let until = ContinuousClock.now.advanced(by: .seconds(5))
                    while ContinuousClock.now < until {
                        let n = poll(&descriptor, 1, 100)
                        if n < 0 && errno == EINTR { continue }
                        guard n >= 0 else { break }
                        if n == 0 { continue }
                        var chunk = [UInt8](repeating: 0, count: 8192)
                        let count = read(descriptor.fd, &chunk, chunk.count)
                        if count == 0 {
                            while child.isRunning, ContinuousClock.now < until { usleep(10_000) }
                            guard !child.isRunning, child.terminationStatus == 0 else { break }
                            continuation.resume(returning: bytes)
                            return
                        }
                        guard count > 0, bytes.count + count <= 4 * 1024 * 1024 else { break }
                        bytes.append(contentsOf: chunk.prefix(count))
                    }
                    throw FunnelProblem.offline
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let until = ContinuousClock.now.advanced(by: .seconds(2))
        while process.isRunning, ContinuousClock.now < until { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    static func runWorkerIfNeeded() {
        let args = CommandLine.arguments
        guard args.dropFirst().first == flag else { return }
        let parent = getppid()
        var info = stat()
        guard args.count == 4, parent > 1, args[2] == String(parent),
            let port = UInt16(args[3]), port >= 1024,
            let record = ProcessInfo.processInfo.environment[recordKey], record.hasPrefix("/"),
            fstat(STDIN_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
            sameExecutable(as: parent)
        else { exit(EXIT_FAILURE) }
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        do {
            let process = try tool(["funnel", "--https=8443", "http://127.0.0.1:\(port)"])
            guard getppid() == parent, poll(&input, 1, 0) == 0 else { exit(EXIT_FAILURE) }
            let own = leftover(URL(fileURLWithPath: record))
            try process.run()
            do { try own.note(process.processIdentifier) } catch {
                terminate(process)
                exit(EXIT_FAILURE)
            }
            while process.isRunning && getppid() == parent {
                let n = poll(&input, 1, 250)
                if n > 0 || (n < 0 && errno != EINTR) { break }
            }
            terminate(process)
            if !process.isRunning { own.forget(process.processIdentifier) }
            exit(EXIT_SUCCESS)
        } catch { exit(EXIT_FAILURE) }
    }

    static func sameExecutable(as pid: pid_t) -> Bool {
        guard pid > 1, let own = executable(pid: getpid()) else { return false }
        return executable(pid: pid) == own
    }

    private static func executable(pid: pid_t) -> String? {
        var bytes = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
        return bytes.withUnsafeBufferPointer { pointer in
            pointer.baseAddress.map { String(cString: $0) }
        }
    }
}
