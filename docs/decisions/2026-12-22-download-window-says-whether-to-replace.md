# The download window says whether to replace Recall

Opening Recall inside the download window used to say "Don't replace it with this download" to everyone. That was meant for the ad hoc preview. It's wrong for someone moving to a Developer ID signed copy, where replacing the old copy is the only way.

The message now looks at the copies in both Applications folders, and at the running one if it's somewhere else:

- **No copy:** drag Recall into Applications.
- **An older copy, or one with another signer:** replace it, in the folder where it is. The source installer uses the Applications folder in the home folder, but the disk image's shortcut goes to the main one. Following the shortcut would leave two copies.
- **A newer copy:** keep it.
- **The same signed copy, or a download without a Developer ID signature:** keep the installed one.
- **Two copies and neither is running:** it says so and leaves the choice to the person.

A button shows the installed copy in Finder. Recall doesn't replace anything itself.
