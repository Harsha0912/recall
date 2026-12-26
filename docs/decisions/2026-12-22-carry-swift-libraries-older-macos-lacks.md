# Carry the Swift libraries older macOS lacks

An app built with Xcode 27.2 didn't open on macOS 14.8.7: "Library not loaded: @rpath/libswiftCompatibilitySpan.dylib". Newer Swift code uses this library on macOS versions that don't have `Span` themselves. Xcode copies such libraries into apps it builds. `swift build` doesn't, and `scripts/build-app.sh` packs the app itself.

- `build-app.sh` now reads which `@rpath/libswift…` libraries the two programs need and copies them from the toolchain they were built with into `Contents/Frameworks`, arm64 only. It signs them like the other frameworks, and a shipping build checks their signature too.
- If the toolchain doesn't have one, the build stops, because the app wouldn't open.
- Both programs also had a search path into the Xcode that built them. On a Mac with Xcode, that hid the missing library, so the build removes such paths.
- At the end, the build stops if a program needs an `@rpath` library that isn't in the app. `scripts/distribute.py` checks the same again before a release, and accepts a library that is marked for both macOS and Mac Catalyst, as Apple's are.
- `/usr/lib/swift` comes first in the search path, so a macOS that has the library uses its own.
- Xcode 26.6 marks the library as optional, so an app built with it opens without it. It is copied then as well.
- Swift's license is in `scripts/licenses/swift/`, so it is part of the license notices.

This doesn't change which macOS versions Recall supports.

See `scripts/test-build-signing.sh` and `scripts/test_distribute.py`.
