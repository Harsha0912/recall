# Keep the Google OAuth client secret out of the repository

Recall signs in to Google Drive as a "Desktop app" OAuth client. Google's token endpoint wants the client secret even with PKCE, so the app has to carry it. Google says a desktop app cannot keep that secret, since anyone can read it out of the app, and PKCE is what protects each sign-in.

Recall is going to be open source on GitHub, so the secret is still not committed. A committed secret gets flagged by secret scanners, and every fork would sign users in as our client, under our quota and our consent screen. Instead:

- `scripts/build-app.sh` reads `RECALL_GOOGLE_CLIENT_ID` and `RECALL_GOOGLE_CLIENT_SECRET` from the environment or from `google-oauth.env` (git ignores it) and writes them into Info.plist.
- A release is built by hand on one Mac and reads the two values in the same way. No GitHub workflow has them. (Corrected December 23, 2026: this said GitHub Actions secrets.)
- A build without them works as before; `GoogleClient.fromInfo` returns nil and the Drive setting can say it is not available in this build. The README tells forks to make their own client.

Cost: a contributor who builds from source cannot try Drive without setting up a Google client first.

Code: `Sources/RecallDrive/GoogleClient.swift`, `Sources/RecallDrive/GoogleSignIn.swift`, `scripts/build-app.sh`. Tests: `Tests/RecallDriveTests/GoogleSignInTests.swift`.
