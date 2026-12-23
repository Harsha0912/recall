# Leave the index and debug info out of the test build

The check builds Recall's tests with `--disable-index-store -debug-info-format none`. The index is for editors and the debug info is for debuggers. The tests use neither.

- On a cloud Mac with GitHub's Xcode, rebuilding after an ordinary change took 72 seconds instead of 81, taking turns twice.
- A clean build folder is about 2.3 GB unpacked instead of 3.2, so the cache is quicker to restore and save. A folder that was first built the old way keeps its old index, so the saving only arrives with a fresh cache.
- In the crashes we tried, the log was the same either way. Some name the line, such as `fatalError`. Others, such as an array index out of range, don't.
- Recall.app isn't affected. `scripts/build-app.sh` makes its own release build.

The first build after this change starts over, because the flags are different.
