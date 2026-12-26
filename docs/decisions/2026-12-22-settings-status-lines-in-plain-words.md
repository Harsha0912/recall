# Say in plain words what went wrong in Settings

The Google Drive lines in Settings showed raw error text when turning off "Keep old video and audio on Google Drive" failed, and one fixed sentence when signing in failed. They now say what happened, what is still true and what to do. **Copy Details** copies the technical text, as the alerts do. It is a row in Settings and not an alert, because sign-in ends in the browser and an alert would take over the screen later. It shows on the Status page, and under Storage while that older setting is on.

A line never sounds safer than the facts:

- If turning the older setting off fails, the line says that it is still on. If Recall had started on deleting the copies, it says some or all may already be gone.
- If only removing the saved Google sign-in fails, the line says that the setting is off and that the sign-in wasn't removed. It promises another try only when Recall has noted the sign-in in `google-setup`, because only then does the next start try again. There is no button for it: `signOutIfUnused` knows whether the full backup or an older backup still needs the sign-in, and a button beside it could take it away from them.
- If turning the setting off fails because Google refuses the sign-in, the button to sign in again shows until signing in works, the setting is off or Recall reopens. After reopening it shows again if no sign-in is saved.

The line names the older setting, because "Google Drive" alone could also mean Back Up Everything.

A setting of the wrong type in `config.json` is now named, with what it must be. Before, one long message listed other settings and left out the apps and sites hidden from AI apps. It gives no example values for groups of settings, because copying one could turn something on or off or shorten how long history is kept.

The way back at the top left of Settings says **Back to Search**, because it sits right above **Search Settings**.

See DriveProblemTests, WrongSettingTypeTests and MenuModelTests.
