# Write the download window's look without Finder

The disk image opens with its own background, a large Recall icon, an arrow to Applications and one line that names both steps: drag Recall to Applications, then open it from there. In a trial install, the app was dragged correctly and then opened from the download window, so the line includes the second step.

Finder keeps a window's look in a `.DS_Store` file. The usual way to make one is to script Finder, which needs a logged-in screen and an Automation permission. `scripts/disk_image.py` writes that file directly instead. The same version always gives the same bytes. The file names only the disk and the picture on it, never a folder on the Mac that built the release.

`scripts/make-install-picture.swift` draws the background for ordinary and sharp displays into one `.background.tiff`. The words and the arrow use the logo's navy and the deeper coral of its dot, which shows up better on this light background than the lighter coral. Finder shows the same light picture in dark mode.

`scripts/distribute.py` draws the picture before anything is sent to Apple, and puts both files next to the app before it makes the image, so signing, notarizing, stapling and checksums still come after the image is finished. `release` and `verify` refuse any hidden item other than these two ordinary files. The Finder settings must be exactly what the script writes for that version, so a release is verified with the script from its own revision. The picture must be a TIFF without a path under `/Users`, `/private` or `/var/folders`, or one that names the account. The volume name and the visible items stay the same, because `DownloadLaunch.swift` uses them to notice a copy opened from the download window.
