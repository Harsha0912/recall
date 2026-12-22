# Tests that open windows run only on a virtual Mac

Some app tests need a real window, for example to click in it. On a Mac someone is using, even a
see-through window is in the way. Twelve tests do this. They are marked `.opensAWindow` and run only on
a virtual Mac, such as GitHub's. Anywhere else they skip themselves and say so, whoever starts them.

No setting turns them on, so no script can do it by mistake. `RECALL_WINDOW_TESTS=0` turns them off
on a virtual Mac.

On a virtual Mac, and always on GitHub, `scripts/ci.sh app` fails if a marked test didn't run and
pass. So if GitHub's Macs ever stop looking virtual, the check fails instead of quietly testing less.

Five were found by running all the app tests with a hook on AppKit's window, activation, menu bar and
modal calls, and comparing with the windows macOS listed for the test program. The two agreed. The
sixth came in with the Timeline's Back button and was found by reading. No test made the test program
active or showed it as an app.

Six more arrived with the new Settings while this was being written, and nobody marked them. So a mark
alone isn't enough. `RecallWindowBlock` is built into the app tests and starts before any test does. On
a Mac that isn't virtual, or if it can't tell, it stops the calls that show a window, panel, sheet,
alert, popover, menu or menu bar icon, that bring an app to the front, or that open something in
another app. Nothing appears, and the test that tried fails with a message that names the call. If any
of those calls can't be stopped, no test runs. The app itself doesn't contain any of this. Test groups
that share a program with the app tests are covered too.

The block covers AppKit's public calls. Something drawn without them wouldn't be caught. Neither
would a macOS permission question, because those start from plain C calls. Tests replace them. A test
that starts another program, such as `/usr/bin/open`, isn't covered either.
