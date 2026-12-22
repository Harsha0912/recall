# The download window says whether to replace Recall

Opening Recall inside the download window used to say "Don't replace it with this download" to everyone. That was meant for the ad hoc preview. It's wrong for someone moving to a Developer ID signed copy, where replacing the old copy is the only way.

The message now looks at the copies in both Applications folders. A copy that's running counts first, wherever it is.

- **No copy:** drag Recall into Applications. If there is one in another folder, open that first: Recall finds a running copy anywhere, and can then compare them.
- **An older copy:** replace it, in the folder where it is. The source installer uses the Applications folder in the home folder, but the disk image's shortcut goes to the main one. Following the shortcut would leave two copies.
- **A newer copy, or one with a newer history format:** keep it.
- **Recall can't tell:** it says so and gives two equal choices, without steps.
- **The same release:** keep the installed one.
- **A download without a Developer ID signature:** never replace anything.
- **Two copies and neither is running:** it asks the person to open the one they use and then the download again. The running one counts.
- **A copy it can't read:** Recall can't tell.
- **A renamed copy:** no replace steps, because dragging the download in would replace whatever is called Recall there instead.

A button shows the installed copy in Finder. Recall doesn't replace anything itself.

## Which copy is newer

The version comes first. Every build so far says 1.0.0, so for equal versions the build script now adds the date of the commit the app was built from, as `RecallCommitDate`: whole seconds since 1970, so without a time zone. It's only added to builds from a clean checkout, and the commit is public anyway. A missing, equal, odd or future date means Recall can't tell, and so does a copy without a history format, on either side.

Copies built before this change have no date, so Recall can't tell for them until their next build.

The date is that of the commit, not of the code around it. A new commit on an old branch looks newer than it is. When the installed copy is such a build, the advice is to keep it. Releases are built from `main`. The date isn't used to choose updates.
