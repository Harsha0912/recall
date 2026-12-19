# Give a signed launcher direct access to recorded images

The old chat code helped the user identify one connection. It also required a trip to Settings before each new session could request a preview. A blocked frame could leave a client waiting for a review that never appeared.

## What changes

Screen images still start off. The ordinary text server and local HTTP server have no screen image tool. After setup the registered visual connection can ask immediately for an individual review. Existing registrations have no full image grant. There is no separate code entry step.

In Settings → AI Apps, enable Screen Images for AI Apps, open Manage and check the launcher shown for the connected session. **Allow Full Image Access** saves one grant against the registration, signing team and launcher identifier. Only a live connection can be selected. All present and future connections with that registration and signed launcher can request eligible images without a review. A matching signed update of the launcher keeps this choice.

The setup name comes from the existing registration. It does not establish the title of a chat or the identity of a person. A user-wide connection can serve multiple projects. The launcher may send visible secrets to its model provider. Text masking does not sanitize pixels. Only use full access if that scope is appropriate.

## Changing the choice

- **Turn Off Full Access** removes the grant even when the client is disconnected. Future image requests need a review. Changing a grant withdraws pending attempts. A replacement grant gets a new identity.
- **End Session** closes the selected connection only. **Remove** removes the registration and the saved grant. A newly registered copy needs a new choice.
- Lock, sleep, quit and turning off screen images close connections. A saved choice remains for the next connection after unlocking and enabling sharing. A different launcher cannot use it.
- Another chat cannot fetch an approved request or take over a pending review. An empty or unavailable preview fails instead of asking the user to wait. No local review is presented for full-access requests.

## Limits and verification

The signed relay, launcher validation, original recording policy, screen exclusions, evidence checks and existing limits still apply. Requests use one time, one close-up, or up to three stills within a minute. There is no raw video stream. No microphone access or recording setting is changed by this permission.

The server verifies the image source and the grant again during delivery. The relay checks the release against that same connection before returning bytes. Nothing can recall data already delivered. The in-app tests use fake signed identities and the server tests use generated recordings. A real signed launcher and its actual model connection need separate verification.

Before looking up frames, the relay reserves the current connection and permission. A changed grant, revocation, disconnect or replacement request invalidates the reservation. An older request cannot inherit a later grant.

Setup, grants and revocation use the same nonblocking directory lock across processes. A competing edit can ask the user to retry. Stale approvals cannot recreate a removed registration. A connection receipt may be omitted during a competing edit. A response already handed to the socket cannot be recalled.
