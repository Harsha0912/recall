# Keep the times of files that didn't change

The build tools decide what to compile again by looking at file times. Every GitHub check starts with a fresh checkout, where every file has a new time. The test build also compares contents, but the release build doesn't, so it compiled all of Recall's own code again for every check of `main`.

After a test build, `scripts/ci_times.py save` writes each source file's SHA-256 and time into `.build`, which is what the cache keeps. Before the next build, `restore` gives files their old times, one module at a time:

- A module counts as changed if any of its files was changed, added, deleted or renamed. So does every module that uses it, directly or through another module. Their files keep their new times, so they are built exactly as they were before this change.
- If `Package.swift` or `Package.resolved` changed, or anything can't be read or placed in a module, no file gets its old time.

The build tools only watch the modules that `Package.swift` lists for a target. `RecallApp` uses `RecallScreen` without listing it, so going file by file could have left the app built for an older `RecallScreen`. Following every step of the chain prevents that.

- A change to the app's own module only is the case that gains most. A change to storage, which nearly everything uses, takes as long as it did.
- **This relies on the cache starting clean when `Package.swift` changes.** If `Package.swift` stops listing a whole resource folder, the old copy stays in a restored build folder, and in Recall.app. That was already so before this change, and keeping file times doesn't fix it.
- It only runs on GitHub, so nobody's own checkout is touched.
