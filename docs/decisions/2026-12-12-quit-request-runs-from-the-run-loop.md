# A quit asked for by `recall quit` is started from the run loop

`recall quit` writes a request into `control.json`, and the app handles it inside a main-actor task. That task used to call `NSApp.terminate` directly, and the app never quit.

## Why it hung

`applicationShouldTerminate` answers "later", starts a main-actor task that waits for the sources to stop, and replies when they have. `terminate` meanwhile waits in a nested event loop for that reply. The main queue does not start a second job while one is still running, and the job that called `terminate` was still running, so the task that would send the reply never started. The verification run found it: the app sat in "stopping" for good and a `sample` showed the main thread inside `terminate`.

The menu's Quit Recall and the install scripts were never affected. They reach `terminate` from an event the run loop delivers, not from a queued job.

## What changed

The quit request now asks the run loop to call `terminate` (`RunLoopCall.soon`, which uses `RunLoop.perform`). By then the task that read the request has ended, so the nested loop can run the stop and the reply.

## What is and is not tested

A unit test shows the call is not made inside the caller and is made when the run loop turns. A test cannot show the real property, that the app exits, because a test is itself a main-queue job and reproduces the hang. That needs a run of the app: start recording, run `recall quit`, and expect "has quit" within a few seconds.
