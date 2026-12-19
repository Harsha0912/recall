# Check recorded images through a local client

A readable local movie, a registered tool and a successful text search can all coexist with a missing screenshot. A useful check needs to verify the image that actually reaches the client.

Use the signed Codex executable with an empty profile and a local Responses endpoint. The endpoint issues a fixed sequence of requests. It checks three different generated patterns in the returned JPEGs, then asks for the exact same frame again. It refuses unrelated results, hidden images, extra metadata on refusals and lost connections that could be mistaken for consent changes.

Keep two kinds of evidence separate. The repeatable generated check uses the real recording, storage and MCP implementation with controlled inputs. The attended desktop check uses a signed, verification-only copy and a real local session. A person supplies macOS permissions and the disposable full image grant. A fresh registration must ask for review again.

The desktop test needs an empty login because recording can include unrelated windows. The helper asks for pause before closing the fixture and verifies the state of both screen sources. A second process watches for a disconnected supervisor or a capture timeout. The receipt reports app exit, session drain, workspace removal and test-key removal separately. An operating system interruption can still leave work to clean up. No production recording or sharing default changes.

The [runbook](../visual-verification.md) lists the tests, their limits and the meaning of each result.
