# Picture reading tests use their own queue

The `RecallScreenTests` run got stuck once in 314 runs, until the 25 minute limit. With Swift's shared pool limited to one thread, `OCRTextReaderTests` got stuck every time, on `main` too: Vision waited for more work on that pool while the test held its only thread.

- The tests now read pictures on a queue of their own, as `OCRFallback` does in the app.
- Each read ends after two minutes with an error that names the test. The first read on a new Mac may be slow, so the limit isn't shorter.
- It isn't proven that this caused the one stuck run, because that run had more threads.
