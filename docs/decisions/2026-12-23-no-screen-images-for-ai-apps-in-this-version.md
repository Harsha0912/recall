# Send no screen images to AI apps in this version

December 23, 2026

Pictures for AI apps stay off until they're ready. The app already says so in [Say that AI apps don't get screen images yet](2026-12-22-say-images-for-ai-apps-come-later.md). Now the code decides it in one place too: `AppDelegate.screenImageOrigin` is `VisualUnprovenOrigin`, which confirms no picture. Over the `recall-visual` server and over Remote MCP, no picture of the screen is sent unless it confirms it.

- **What the AI app hears:** the same reply as before, that this version can't send screen images yet and to use the text tools.
- **What the person sees:** when Recall finds no picture it may send, the AI Apps window says "Images don’t work yet. What you allow takes effect with a later update." Before, it told them to turn on more recording, check **Hidden from AI** or try again, which can't help in this version. The hints about the app in front and a second display stay as they are, because they can't appear now.
- **What stays:** the switch, the apps someone allowed, their choices and the image test card. Nothing saved changes.
- **The check with a person at a test Mac** in [Visual verification](../visual-verification.md) expects pictures, so it can't pass until then. Its generated check still works.

`ScreenImagesStayOffTests` asks for a picture as an app with full access, as an app that asks each time, and over Remote MCP.

The change that makes images work (#902) sets `screenImageOrigin` back to `VisualCoverageOrigin()`, together with the sentences named in the note above and the one in [Visual verification](../visual-verification.md). The expectation in `VisualSharingServiceTests` and `ScreenImagesStayOffTests` change with it. It also brings back the separate hints for `.noMatch`, `.unverified` and `.withheld` in `VisualAccessModel`, and their check in `VisualAccessModelTests`.
