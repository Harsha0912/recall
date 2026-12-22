# Picture reading tests use their own queue

On a cloud Mac, the `RecallScreenTests` run got stuck once in 314 runs, until that job's own 25 minute limit. With Swift's shared pool limited to one thread, `OCRTextReaderTests` got stuck every time, on `main` too: Vision never finished while the test held the only thread.

- The tests now read pictures on a queue of their own, as `OCRFallback` does in the app.
- A test stops waiting after two minutes and fails by name. The first read on a new Mac may be slow, so the limit isn't shorter. A stuck read itself can't be stopped and keeps its thread until the run ends.
- It isn't proven that this caused the one stuck run, because that run had more threads.
