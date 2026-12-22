# Keep one compiled copy of the default waits

Several initializers and functions in RecallKit, RecallServer and RecallAudio that other modules call take an async wait, so tests can replace it. The default used to be a closure written in the parameter itself.

Swift compiles such a closure into the library and again into every file that uses the default. With Swift 6.3.3 the copies can disagree on how much memory they need, and the linker can take the code from one copy and the size from another ([swiftlang/swift#92017](https://github.com/swiftlang/swift/issues/92017)). The process then stops with "freed pointer was not the last allocation".

The defaults now read a stored value from `Waits` in RecallCore, so for these defaults only RecallCore holds the code. The waits themselves are unchanged.

New initializers and functions with an async wait that other modules call should use `Waits` too. Don't turn these defaults back into closures.
