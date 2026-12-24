# Keep the previous signed bundle offline during a schema upgrade

The first new app or command to open the database can migrate it. Even a permissions check runs the new command. For a signed schema increase, use `scripts/install.sh --app "$REVIEWED_APP" --attended-upgrade` after independent release approval. A normal signed replacement with different schema stamps stops, even with `--force`. Two unstamped builds still follow the legacy path and provide no migration assurance.

Before starting, verify the intended artifacts, signing identity, permissions, Drive support, compatible migration and recovery plan. Wait for calls to finish. Quit the app and all commands and prevent other clients from restarting them. The process checks include installed paths, process names and open executable files visible to the caller, including use through alternate links. They cannot exclude concurrent launches or processes outside that visibility.

The attended path requires two signed, stamped builds with matching teams, unchanged app and command designated requirements and the existing absolute command link. It leaves that link in place and moves the old bundle into a private staging directory without an app extension. It runs neither build. The installer uses system Python and a single same-volume rename swap. There is no two-step fallback. If interrupted, check both identities before proceeding. The exchange location contains the candidate until the swap succeeds.

The retained bundle is only for recovery before migration. Never run or restore it if the new build may have opened the database. The installer neither inspects nor restores data. Launch the reviewed new app manually when ready. Verify migration, retained history and benchmark intervals, capture, search, MCP and Drive before removing the retained bundle. If validation fails, keep both builds stopped and review recovery separately.

See `scripts/install.sh` and `attendedUpgradePreservesTheStoppedSignedInstall` in `Tests/RecallCLITests/InstallScriptTests.swift`.
