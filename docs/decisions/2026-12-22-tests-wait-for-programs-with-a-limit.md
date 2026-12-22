# Tests wait for the programs they start with a limit

On December 22, full test runs stopped forever in `Process.waitUntilExit()`, in two tests of the recording lock. The program they waited for had already ended. Both tests had an `await` between starting the program and waiting for it, so the wait could run on another thread than the start. In the stack samples, Foundation was still running that thread's run loop, waiting for a notice that never came.

The tests that used `waitUntilExit()` now start their programs through `TestProcess` or `runProcess` in `RecallProcessTestSupport`. It checks whether the program has ended and sleeps in between, so it needs no run loop and holds no test thread. It reads the output while the program runs, so a full pipe cannot stop it. After 5 minutes it stops that one program and fails the test with the program's name and output.

The helper is its own small target because the storage, screen and command tests don't use `RecallTestSupport`, which would bring in the server and the search model code.

The app and the `recall` command still use `waitUntilExit()` in two places. Both start the program and wait for it in the same function with no `await` in between.
