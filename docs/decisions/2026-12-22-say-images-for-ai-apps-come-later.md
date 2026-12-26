# Say that AI apps don't get screen images yet

December 22, 2026

In this version, AI apps get text from Recall but no pictures of the screen. The settings for it are there, so a person could set everything up and then wait for a picture that never comes.

Recall now says so wherever images can be allowed: **Screen Images for AI Apps** in Settings, **Screen images** in the AI Apps window, the image choice and the paired page for Remote MCP, **Cloud AI Apps**, and `recall connect --visual`. An AI app that asks for an image is told the same, so it can use the text tools instead of asking again. After the image test card, Recall tells it that real images aren’t sent yet.

- **Only words change.** The switches, what they allow and what is shared stay as they were.
- **The switches stay permissions.** They are saved, so what someone allows now takes effect once an update makes images work. The sentence says that, and to allow only what you want to share, so nobody turns one on thinking it can't do anything.
- **The AI app gets the same reply for every reason,** as before.

The change that makes images work takes these sentences out again: `ScreenImagesNotice`, the places that use it, the README, `docs/FEATURES.md`, `docs/first-run.md` and the check in `scripts/visual_loop/core.py`.
