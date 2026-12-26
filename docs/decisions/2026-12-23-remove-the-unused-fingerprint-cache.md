# Remove the fingerprint cache that capture never used

`FingerprintCache` in `RecallScreen` and its test are deleted. The `DECISIONS.md` entry "2026-12-12: A fingerprint cache for revisits, not yet wired into capture" describes it and what connecting it would need. Nothing connected it, and no current plan needs it. Capture still checks for an exact repeat only against the last screen, through `ChangeDetector`.

## What it costs

Someone who wants the cache later has to bring it back from Git. Commit `9de3e63b7` still has it, in `Sources/RecallScreen/FingerprintCache.swift` and `Tests/RecallScreenTests/FingerprintCacheTests.swift`. Nothing changes for people who use Recall.
