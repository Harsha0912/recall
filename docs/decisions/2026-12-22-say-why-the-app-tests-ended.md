# Say why the app tests ended early

December 22, 2026

The app tests once ended on GitHub in the middle of a test, with no failed check and no crash message. It didn't happen again in 1,657 repeats on other Macs, so its cause isn't known.

- If the summary line is missing, `scripts/ci.sh app` prints the exit code of `swift test` by itself. Without it, a test program that quits normally with 0 looks the same as one that ends with an error.
- On GitHub it also prints new crash and memory reports, and what macOS logged about the test program in the last two and a half minutes. On your own Mac it reads neither.
- The meeting notes tests, where it happened, record which code called `exit`.
- A pass or an ordinary failed test prints nothing extra, and what counts as a pass hasn't changed.
