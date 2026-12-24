# Record the microphone as soon as its permission arrives

When the microphone permission was missing, Recall looked again only every 30 seconds ("Retries are slow on purpose" in `DECISIONS.md`). After someone allowed the microphone, their voice wasn't recorded until the next look, and the menu kept asking for access.

The app already reads the permissions for other reasons: about once a second while the setup page or the guide beside System Settings is open, every 2 seconds on the last page of setup, with each look at the screen for the status file, on the Permissions page of Settings, and when someone asks for access from the menu. Those reads now go through `PermissionWatch`. It reports a permission that was missing at the last read and is there now. A microphone recorder that was waiting for it then looks at once.

There is no new timer. The 30-second look stays for a change that no read noticed. With no Recall window open, the next look at the screen is usually 2 seconds away with the default settings, and up to 10 seconds when nobody uses the Mac and the screen doesn't change.

The recorder checks the permission itself before it starts. When the report comes during a pause, while the Mac is locked or asleep or after a stop, it starts nothing. A microphone that is turned off stays off. If a pause or a delete comes while the sound is starting, or a lock or a quit that lasts until the start ends, nothing heard until then is saved. A permission that seems to come and go never starts a second recorder and never ends a pause.

## Only the microphone

System sound and screen video need the Screen Recording permission. On macOS 14.8.7 a small test app that kept running still didn't see that permission about 50 seconds after it was allowed. After it was opened again it did. It saw the microphone permission at once. So a report about Screen Recording would never come there, and one more path that can start a recording isn't worth having for nothing. It was tried once, in a virtual Mac. Newer versions weren't tested. If one of them tells a running app, the same report can start system sound and video too.

What it costs: one more path that can start a recording.

Files: `PermissionWatch.swift`, `StreamRecorder.swift`, `AudioRecorder.swift`, `AppDelegate.swift`, `AppDelegate+Sources.swift`, `AppDelegate+Actions.swift`, `OnboardingWindow.swift`. Tests: `PermissionArrivalTests.swift`, `PermissionWatchTests.swift`, `PermissionArrivalAppTests.swift`. No test covers the connections in `AppDelegate` or the read on the last page of setup.
