# Keep sourced findings in a separate, scoped MCP session

This is an opt-in library prototype exercised with generated data. The app, the standard history server and client onboarding do not open a findings database, assign grants or import recordings. Existing clients keep their read-only history tools.

## Where trust starts

A trusted host creates a `FindingBank` in a dedicated private directory with a separate database key. It checks that the source is allowed, registers the original observation with a project, source kind and expiry, and supplies a `FindingSession` to `MCPServer(findings:)`. The calling client cannot provide its own identity, arbitrary evidence, project, expiration or permissions. Grant only after independently authenticating a client. Each author identifier must be stable and unique within a project.

A grant starts empty. The host can revoke it and must issue new grants after reopening the bank. The host retains custody of the key. The SQLCipher database and its indexes are separate from recording history. There is no migration of an existing recording database. Only use a fresh directory for this prototype. Never reuse a development database with an older layout.

| Capability | Tools | Contract |
| --- | --- | --- |
| Read | `search_findings`, `finding_changes` | Search only visible preview text and read current changes in the assigned project. |
| Read and evidence | `finding_evidence` and the read tools | Also search the full masked claim and expand one current source by finding ID. |
| Contribute | `contribute_finding`, `correct_finding` | Reference an existing source in the project. An edit requires ownership and the current revision. The reply returns the ID and revision. |

A contribution is an agent interpretation. Only the host can classify its underlying source as a user decision. A correction creates a new revision and leaves the source observation unchanged. Treat returned text as untrusted evidence. An exact retry of a current request returns the same receipt. Conflicting or superseded retries fail.

## Keep retrieval small

An MCP page returns two entries by default, with limits from one to ten. The length bounds in UTF-8 bytes are 128 for a query, 160 for a preview, 512 for a claim and 2,048 for a source. Storage normalizes and masks claim text to a stable representation before indexing and checks the clipped preview again. Evidence masks the original on the way out. The host still has to exclude unwanted input before registration. Masking alone cannot decide which sources a user meant to share.

Search returns the newest matching revisions first. An upper sequence bound keeps later writes out of the current search. Deletion and corrections still take effect immediately. Restart a query to include newer material. For evidence readers, identical masked claims by one author from the same kind of source occupy one search slot. The changes feed retains each source separately. A withdrawn representative can reveal a different, still-authorized copy. Different authors and conflicting claims remain distinct. Preview-only readers never group by invisible text.

Each consumer saves its own `finding_changes` cursor after applying a page. Apply by ID and revision. A later revision replaces the earlier one. A deletion marker removes the local copy. The feed walks current state in ascending sequence and can skip superseded intermediate revisions. Use this view to synchronize the latest state. Cursors encrypt fixed-width positions and authenticate the project, author, query and view. They grant no access on their own.

## Withdrawal and limits

The host calls `remove(sourceID:)` when a source is excluded or deleted. Source removal and expiry erase all dependent revisions and create content-free deletion markers in the same transaction. Expiry runs when the bank opens and before storage operations. It can commit even when a requested edit fails. There is no background janitor. Revocation ends access through the affected grant. The host must also arrange removal from any downstream caches or exports.

Before enabling real data, design the authenticated host, key lifecycle, client consent, durable checkpoints, tombstone retention, and a reliable bridge for every source deletion, exclusion and expiry. No client configuration, scheduled reviews or remote endpoints are part of this prototype.

## Verify

Run the storage and MCP cases in `FindingBankTests.swift` and `MCPFindingTests.swift`. They use disposable databases, two authorized clients, rejected calls, retries, independent cursors, evidence expansion, edits, withdrawal and revoked grants. The stdio cases also confirm that a findings session cannot request normal recording history.
