# Rehearse MCP search on a disposable library

Run `ProviderNeutralSearchTests.providerNeutralSearchLoop()` in
`Tests/RecallServerTests/ProviderNeutralSearchTests.swift` only when
`RECALL_GENERATED_SEARCH_LOOP` names a fresh private exchange directory.
The test checks the generated records before applying the hidden app filter.
It passes listed requests to `MCPServer.handle` and returns its bytes unchanged.
This exercises keyword search and outgoing masking without a listener or model.

The test refuses speech through `SearchProviding` unless
`RECALL_GENERATED_SEARCH_SPEECH=1`. This models a decision for generated text
only. It proves nothing about provider identity, real grants or network delivery.
Discovery returns the local tool catalog, but the loop accepts only the search
cases in `ready.json`. The driver owns the exchange files and must remove them.

Use `scripts/remote-search/run.py` to drive the test with two SDK clients on
loopback. The temporary endpoint advertises only search and accepts five
generated examples. Keeping simulated approval in the driver lets us test
revocation and disconnection without adding a transport to the app. The cost
is a separate SDK setup and a test that cannot verify real account consent.
