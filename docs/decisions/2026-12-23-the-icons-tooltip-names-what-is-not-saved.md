# The icon's tooltip names what isn't saved

The tooltip is also what VoiceOver reads for the menu bar icon. It said only "Recall is recording." when no microphone was connected. With a skipped microphone permission, it didn't mention that something else wasn't saved.

It now adds "No microphone is connected." and, after a missing permission, "Recall recording is limited." The missing permission still comes first. The icon's picture is unchanged. This replaces "The icon's tooltip is unchanged" in `2026-12-22-a-declined-permission-hides-no-other-failure.md`.

During call notes the tooltip still doesn't mention lost sound, because the icon isn't told about call notes. The menu says it.
