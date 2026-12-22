# Say in plain words what went wrong in Settings

The Google Drive lines in Settings showed raw error text when signing in or turning off failed. They now say what happened, what is still true and what to do. **Copy Details** under the line copies the technical text, as the alerts do. It is a row in Settings and not an alert, because sign-in ends in the browser and an alert would take over the screen later.

A line never sounds safer than the facts:

- If turning off Google Drive fails, it says Drive is still on. If Recall had started to delete the copies, it says some or all may already be gone.
- If only removing the saved Google sign-in fails, it says Drive is off and that the sign-in is still there, also after a restart, with a **Remove Google Sign-In** button. If the Keychain can't be read, it says that Recall couldn't check, and the button stays. It doesn't suggest removing Recall in the Google Account, because that might delete copies someone chose to keep. It doesn't suggest turning Drive on and off either, because that could upload recordings again.
- If Google no longer accepts the sign-in, the button to sign in again shows until signing in works, Drive is off or Recall reopens. After reopening it shows again if no sign-in is saved.

A setting of the wrong type in `config.json` is now named, with what it must be. Before, one long message listed other settings and left out the apps and sites hidden from AI apps. It gives no example values for groups of settings, because copying one could turn something on or off or shorten how long history is kept.

The way back at the top left of Settings says **Back to Search**, because it sits right above **Search Settings**.

See DriveProblemTests, WrongSettingTypeTests and MenuModelTests.
