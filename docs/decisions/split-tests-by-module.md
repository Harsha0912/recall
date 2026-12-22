# Each Mac builds only the tests it runs

Both Macs used to build every test, and compiling tests is most of the build. Now `RECALL_TEST_PART` picks a part, and `Package.swift` leaves out the other part's test targets.

- `app-and-audio` is the App and Audio tests. `others` is every test target that isn't one of those two, so a new test target always lands in a part.
- Without the setting, or with `all`, everything is built and run as before. Any other value stops with an error. On GitHub a job that builds or runs tests also stops if the setting is missing.
- `all` is for the job that makes Recall.app and saves the build folder, so the saved folder serves both parts.
- Tests that ran one at a time still do. Each part checks its own named tests.
- On three cloud Macs, building after an ordinary change took about half the processor time for each part, including the savings from leaving out the index and debug info.
