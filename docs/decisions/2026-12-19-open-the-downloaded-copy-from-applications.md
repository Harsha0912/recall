# Open Recall from Applications before setup

The download includes an Applications shortcut. Opening Recall on the disk instead can start setup against a temporary copy that cannot update in place.

After the verification guard and before creating the app delegate, the standard Recall app checks for the read-only Recall disk layout or a macOS App Translocation path. It shows Finder instructions and exits without opening history, requesting permissions or launching another copy. Finder handles copying and any replacement decision. The ad hoc preview has no update feed, so this check uses the app identifier, executable name and launch location independently of the updater. Verification and attended update builds keep their existing launch paths.

Only the bundle at the root of a read-only Recall disk with the expected Applications link gets disk-specific instructions. Ordinary source builds and installed copies on managed read-only volumes still launch. A translocated app gets guidance that works without a mounted disk. The upgrade guide keeps source installations in their existing folder so command links continue to work.
