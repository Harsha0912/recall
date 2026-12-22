# One logo, drawn in code

The app icon is now Recall's new logo: a ring colored like the sky over one day, open at the bottom, with a coral dot. `scripts/make-app-icon.swift` draws it at build time, so no picture has to live in the repository. The sky colors are a short table in that script. At 32 pixels and smaller the ring and dot are thicker and the thin edge is left out.

It stays one `.icns` file with the standard margins, which every macOS from 14 up can show. A layered icon would add the dark, clear and tinted versions that macOS 26 offers, but it needs a second source file, so it is left for later.

The welcome window shows the logo with `RecallLogo`. It shows the running app's own icon, so there is nothing to keep in step.

The menu bar keeps a single-color template image, because macOS recolors it for light, dark and tinted menu bars and a colored one would lose that. It takes the logo's shape: the ring, open at the bottom. The dot, bars, padlock, exclamation mark, cross and three dots inside stay as they were, so each state is as easy to tell apart as before.
