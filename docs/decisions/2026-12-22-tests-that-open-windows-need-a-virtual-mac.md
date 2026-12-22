# Tests that open windows run only on a virtual Mac

Some app tests need a real window, for example to click in it. On a Mac someone is using, even a
see-through window is in the way. Six tests do this. They are marked `.opensAWindow` and run only on
a virtual Mac, such as GitHub's. Anywhere else they skip themselves and say so, whoever starts them.

No setting turns them on, so no script can do it by mistake. `RECALL_WINDOW_TESTS=0` turns them off
on a virtual Mac.

On a virtual Mac, and always on GitHub, `scripts/ci.sh app` fails if a marked test didn't run and
pass. So if GitHub's Macs ever stop looking virtual, the check fails instead of quietly testing less.

Five were found by running all the app tests with a hook on AppKit's window, activation, menu bar and
modal calls, and comparing with the windows macOS listed for the test program. The two agreed. The
sixth came in with the Timeline's Back button and was found by reading. No test made the test program
active or showed it as an app.

Nothing checks for new ones yet. That would need the hook built into the test target. A new test that
puts a window on screen has to be marked by hand.
