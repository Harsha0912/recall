# The download window says whether to replace Recall

Opening Recall inside the download window used to say "Don't replace it with this download" to everyone. That was meant for the ad hoc preview. It's wrong for someone moving to a Developer ID signed copy, where replacing the old copy is the only way.

The message now looks at the copies in both Applications folders. If there's none, it looks at a running copy elsewhere.

- **No copy:** drag Recall into Applications, or into the folder of a copy it couldn't find.
- **An older copy, or one with another signer:** replace it, in the folder where it is. The source installer uses the Applications folder in the home folder, but the disk image's shortcut goes to the main one. Following the shortcut would leave two copies.
- **A copy with a higher version, or a newer history format:** keep it. Every build so far says 1.0.0, so the history format is what shows that an older download can't open the history.
- **Same version, other revision:** the order isn't known. It says to replace, and to keep a copy you built yourself after the download came out.
- **The same release:** keep the installed one.
- **A download without a Developer ID signature:** never replace anything.
- **Two copies and neither is running:** it asks the person to open the one they use and then the download again. The running one counts.
- **A copy it can't read:** try that one first.

A button shows the installed copy in Finder. Recall doesn't replace anything itself.
