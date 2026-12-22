# Keep the times of files that didn't change

The build tools decide what to compile again by looking at file times. Every GitHub check starts with a fresh checkout, where every file has a new time. The test build also compares contents, but the release build doesn't, so it compiled all of Recall's own code again for every check of `main`.

After a test build, `scripts/ci_times.py save` writes each source file's SHA-256 and time into `.build`, which is what the cache keeps. Before the next build, `restore` gives a file its old time only if the same path has exactly the same contents. Changed, new, moved and renamed files keep their new time. If the record is missing or damaged, nothing is touched and everything is compiled as before.

- Building the app after a change to the app's own module only took 24 to 38 seconds on three cloud Macs. A change to storage, which nearly everything uses, takes as long as it did.
- A test build with nothing changed took 8 seconds instead of 24. After an ordinary change it makes no difference.
- With a restored build folder, a test failed as it should after changing a source file, a page file or a test, after renaming a file, and after two files swapped places. Removing a needed file stopped the build. A page file that was deleted was gone from Recall.app too.
- A change to `Package.swift` alone and a change to a pinned library alone were both built again, for the tests and for Recall.app. That was tested without help from the cache's name.
- One thing it doesn't fix: if `Package.swift` stops listing a whole resource folder, the old copy stays in a restored build folder. That was already so, and starting clean when `Package.swift` changes takes care of it.
- It only runs on GitHub, so nobody's own checkout is touched.
