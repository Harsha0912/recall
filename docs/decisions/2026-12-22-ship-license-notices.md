# Put the license notices in the app

Recall is built with 15 packages. Most of their licenses ask that the text goes along with the program, and the app carried none of them.

`scripts/build-app.sh` now writes `Contents/Resources/Licenses.txt` from the exact packages in `Package.resolved`, as they were checked out for that build. A new package is included by itself. A package without a license text stops the build, and `scripts/distribute.py` refuses an app without the file.

Some texts can't be collected that way. The `swift-sentencepiece` package contains Google's SentencePiece, already built, with four other projects inside it, but only its own license. Those five texts are in `scripts/licenses/sentencepiece/`, from SentencePiece 0.2.1, the version named inside that build. Check them when that package changes.

FluidAudio also lists licenses for its speech output and number reading parts. Recall's build leaves those parts out, so their notices are left out too. If `Package.swift` ever turns them on, remove them from `NOT_BUILT` and read them first: one covers word lists under the GPL.

A test fails when either package, or the parts Recall turns on, change, so someone looks at both lists again.

The models Recall downloads later aren't in the app, so they aren't in this file.
