# Say why the app tests ended early

December 22, 2026

The app tests ended twice on GitHub in the middle of a meeting notes test, with no failed check and no crash message. Between the two, 1,657 repeats on other Macs passed.

The second time, the output below showed that the test program quit normally: something stopped the main run loop, and Swift's `main` calls `exit` when that loop returns. AppKit's animation code stops a run loop when an animation ends, and the test had just closed a sheet, so that is the likely source. It isn't proven. Recall's app runs `NSApp.run()`, which should keep going after such a stop. That wasn't tested.

The meeting notes tests and the guard's own test now keep a second loop going inside the first, with `KeptMainLoop` in `Tests/RecallAppTests`. Once one of them starts it, it stays for every later app test in that run. A stop ends only one turn of it. An early end for any other reason still fails the check.

- If the summary line is missing, `scripts/ci.sh app` prints the exit code of `swift test` by itself. Without it, a test program that quits normally with 0 looks the same as one that ends with an error.
- On GitHub it also prints new crash and memory reports, and what macOS logged about the test program in the last two and a half minutes. On your own Mac it reads neither.
- The meeting notes tests, where it happened, record which code called `exit`.
- A pass or an ordinary failed test prints nothing extra, and what counts as a pass hasn't changed.
