# Show the right access steps on macOS 27.3

macOS 27.3 replaced the Accessibility switch for new apps. The list is now called System & App Protection Override. A person clicks +, chooses the app and then either Override System Protections or Choose Apps. Tried with Recall 1.0.1 on macOS 27.3.1 in a virtual Mac on December 24, 2026, one run each:

- Dragging Recall into that list, or into the one for Screen Recording, is refused.
- Choose Apps is the blue button. With only some apps chosen, macOS's ordinary check still says yes. Recall said "Allowed" and saved text only from the chosen apps.
- There is no direct way from some apps to all of them. Recall has to be removed from the list and added again.

So on macOS 27.3 and later the panel starts with the steps for + and never offers dragging. It names the button to click. It prefers the side of System Settings, because macOS's warnings reach below that window and would hide it. When there is no room beside it, it can still be hidden during the warnings. Older versions keep their steps.

Recall also asks macOS whether it may read every app, with `kAXTrustedCheckTargetAllApplications`. It looks the name up while running, because older versions don't have it. A small test app got the right answer on macOS 27.3.1 without access, with one chosen app and with full access. Access that was given before the update to 27.3 couldn't be tried, and a wrong no would tell people to remove access that works. So Recall also asks about the Dock, which hardly anyone chooses, and then tries to read one harmless detail from it. Only when macOS refuses all three does Recall speak of some apps. Someone who chooses the Dock but not every app gets no hint while the Dock is allowed. Then setup, its last page and Settings say that only some apps are allowed, the panel says how to change it, and the menu has a line about it. Without an answer none of this appears.

The recorder doesn't use this answer. It keeps recording whatever it may read. The menu asks at most every 10 seconds.

macOS also asks about each chosen app again the next day, and Recall can't read that app until someone answers. That was tried by setting the clock forward.

Not changed yet: `recall permissions` and the README still describe the old switch, and `recall status` says yes to Accessibility with only some apps.

Files: `EveryAppAccess.swift`, `Permissions.swift`, `OverrideWords.swift`, `PermissionGuide.swift`, `PermissionGuideModel.swift`, `PermissionGuidePlacement.swift`, `OnboardingStep.swift`, `OnboardingModel.swift`, `OnboardingWindow.swift`, `OnboardingView.swift`, `SettingsWindow.swift`, `MenuModel.swift`, `AppDelegate.swift`. Tests: `EveryAppAccessTests.swift`, `PermissionOverrideTests.swift`. No test covers the line in `AppDelegate` that hands the answer to the menu.
