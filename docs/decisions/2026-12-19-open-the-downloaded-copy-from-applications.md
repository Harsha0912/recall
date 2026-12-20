# Open Recall from Applications before setup

The download includes an Applications shortcut. Opening Recall on the disk instead can start setup against a temporary copy that cannot update in place.

After the verification guard and before creating the app delegate, a shipping build checks for the read-only Recall disk layout made by the distribution script or a macOS App Translocation path. It shows Finder instructions and exits without opening history, requesting permissions or launching another copy. Finder handles copying and any replacement decision. The signed update feed keys distinguish shipping builds from source builds. Verification and attended update builds keep their existing launch paths.

Only the bundle at the root of a read-only Recall disk with the expected Applications link gets disk-specific instructions. Installed copies on managed read-only volumes still launch. A translocated app gets guidance that works without a mounted disk. The upgrade guide keeps source installations in their existing folder so command links continue to work.
