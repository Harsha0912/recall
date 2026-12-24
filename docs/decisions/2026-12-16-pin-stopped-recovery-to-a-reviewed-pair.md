# Pin stopped recovery to a reviewed pair with the same schema

After migration, the pre-migration bundle may be incompatible. Use a separately reviewed standby with the same positive integer schema. Check release identity, data compatibility and features independently. Keep all clients stopped throughout the exchange.

Run `scripts/install.sh --app "$STANDBY_APP" --attended-recovery "$CURRENT_REVISION" "$STANDBY_REVISION"` with the reviewed full revisions in order. The installer compares both signed revision stamps and reuses the attended signature, command link, process and atomic exchange checks. It retains the displaced bundle without launching either build or restoring data. Confirm both identities after interruption. Process probes cannot exclude a concurrent launch.

See `attendedUpgradePreservesTheStoppedSignedInstall` in `Tests/RecallCLITests/InstallScriptTests.swift` and the earlier decision on attended signed schema upgrades.
