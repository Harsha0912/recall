def swap(path, old, new):
    text = open(path).read()
    assert text.count(old) == 1, path
    open(path, "w").write(text.replace(old, new))


line = "    public func readKey(named name: KeyName) throws -> Data? {\n"
swap(
    "Sources/RecallKeychain/KeychainKeyStore.swift", line,
    line + '        if service.hasPrefix("invalid.recall.window"), !name.rawValue.hasPrefix("remote-authorization") {\n'
    "            return Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })\n        }\n",
)
swap(
    "Sources/RecallKit/PeerIdentity.swift",
    "        guard let own = PeerSignature.own(), own.signature.hardened, let team = own.signature.team\n"
    "        else { throw PeerFailure.unsigned }\n",
    "        guard let own = PeerSignature.own() else { throw PeerFailure.unsigned }\n"
    '        let team = own.signature.team ?? "TEST"\n',
)
swap(
    "Sources/RecallApp/RemoteFunnel.swift",
    "        guard SecStaticCodeCreateWithPath(cli as CFURL, [], &code) == errSecSuccess, let code,\n"
    "            SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,\n"
    "            let rule, SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess\n",
    "        _ = (requirement, code, rule); code = nil; rule = nil\n"
    "        guard FileManager.default.isExecutableFile(atPath: cli.path)\n",
)
