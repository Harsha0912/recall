# First run

Record a harmless moment and find it again. [Features](FEATURES.md) explains each part.

## 1. Install

### Download for a new Mac

On an Apple Silicon Mac running macOS 14 or later, follow the [download and first-open instructions](distribution.md#install-from-the-download). Drag Recall from the DMG to Applications, eject the disk and open Recall from Applications. If Finder asks to replace a copy, cancel and read [how to move from an older copy](distribution.md#upgrade-an-existing-copy).

When you see **Welcome to Recall**, [continue to permissions](#2-grant-permissions). You can search and replay from the Recall icon in the menu bar. The DMG doesn’t install the `recall` command on your PATH. Skip the Terminal steps throughout this guide, or [set up the command](../README.md#the-recall-command-in-a-downloaded-copy) first.

### Build from source

If you already build Recall from source, follow the [upgrade instructions](../README.md#upgrade).

Building from source requires an Apple Silicon Mac running macOS 15.6 or later with a compatible Xcode 26 or later. The compiled app targets macOS 14 and later.

With a [source ZIP](https://github.com/Harsha0912/recall/releases), extract the archive to a new folder. Open Terminal there and run `scripts/install.sh`. Skip the clone below.

For the latest development version, use the following commands from a folder that does not already contain `recall-source`. If any step fails, stop and read the error.

```sh
git clone https://github.com/Harsha0912/recall.git recall-source &&
cd recall-source &&
scripts/install.sh
```

If Terminal cannot find `recall`, use `~/.local/bin/recall` or follow the PATH instructions printed by the installer.

If the installer warns about an ad hoc signature, read [Why the signing step matters](../README.md#why-the-signing-step-matters) before continuing. Once installation succeeds, run `open ~/Applications/Recall.app`. Look for the Recall icon in the menu bar and a welcome window.

## 2. Grant permissions

Use the welcome window to grant only the permissions you want. For Accessibility and Screen & System Audio Recording, Recall opens the list and shows a small panel. On macOS 27.2 or earlier, drag Recall from it into the list, or choose **Can’t drag it?** for the exact clicks. Each row turns green once Recall has full access. Screen recording can need a restart of Recall first. If macOS asks you to **Quit & Reopen** after granting screen recording permission, do so.

**On macOS 27.3 or later,** you add Recall with **+** instead of dragging it, and Recall's panel shows each step. For Accessibility, click the gray **Override System Protections**, not the blue **Choose Apps**. Click **OK** on all five warnings and scroll down for the last ones. Then click **Allow System & App Protection Override** and enter your password. If you gave Recall access before updating macOS, it should stay. If Recall says access is missing, follow the steps it shows.

**Clicked Choose Apps already?** Recall can then read only the apps you picked. Open **Settings → Permissions** in Recall. If it says **Only some apps**, click **Allow all apps…** and follow the steps: remove Recall from the list, then add it again. If it says **Granted** but Recall doesn't find text from other apps, click **Review…** next to Accessibility. Select Recall in the list, click **−** and enter your password. Then add it again with **+** and click **Override System Protections**.

The TextEdit exercise below requires Accessibility and an active recording. If you skip Accessibility, skip the text test too. A screen preview also needs Screen & System Audio Recording and **Settings → Recording → Save Screen Video**.

## 3. Start recording

Check that recording is paused in the menu bar. In the welcome window, choose **Start recording** only when you are ready. Close private windows first. macOS 15 and later may then ask if Recall can “bypass the system private window picker”. Choose **Allow**, or Recall can’t record your screen. Recording can include other apps and nearby speech. Check that you have permission to record anyone present, then switch to another app and back.

When you see **Recording requested**, check the Recall menu for active sources. If the window shows **Access needed**, choose **Review Permissions…**. After allowing screen recording, quit Recall and open it again. Choose **Open search** to search saved history on this Mac without AI. **Check your first answer** takes you straight to a guided search. Opening the guide gives no app access.

If you closed the welcome window too early, choose **Finish Setup…** in the Recall menu. It’s there while Recall is paused with no end time, until something has been saved. It isn’t there when Recall finds an older history or can’t tell whether there is one. If you skipped setup or just reopened Recall, check the menu before trying to record anything new. Choose **Resume Recording** only when ready. For new screen text, check **Settings → Permissions** for Accessibility and **Settings → Status** for recording status.

## 4. Make a harmless moment

Use made-up words so nothing private is involved.

1. Open TextEdit and type: `purple harbor lantern 4417`.
2. Leave it on screen for 10 seconds.
3. Optional, with the Microphone permission: say "purple harbor lantern" out loud.

## 5. Find it

Click the Recall icon and choose **Search Recall…** or press Option-F. The last page of setup names the shortcut as soon as it works. Type `purple harbor`. Select the TextEdit result and press Return.

To change the shortcut, open **Settings… > Shortcuts**, click the Quick Search shortcut and press a combination such as Control-Option-Command-F. Esc cancels. Clear turns off the shortcut.

The result should show TextEdit and the time you typed it. Opening it shows nearby frames once they are saved, which can take a few minutes. A spoken match appears as audio after transcription. Look for the words you said. You may see a label such as "Speaker 1" or no speaker label. The first transcription can take longer while the speech model downloads.

From the Recall menu, choose **Replay Last 30 Seconds**. If the sample is older, choose **5m**. If Replay is empty, choose **Show the last 5 minutes**. Replay shows saved activity. Frames can take time to appear. Sound stays muted until you choose **Play Sound**.

### Optional check with a connected app

Choose **Check your first answer** after setup, or find it later in **Settings → AI Apps on This Mac**. A connected app may send results to its model provider. If your agent already has Recall tools, ask it directly. You don’t need to copy a setup prompt.

1. In a new, empty TextEdit document, type a unique made-up word followed by a different harmless word. Wait 10 seconds, then hide TextEdit.
2. Search locally for the first word. Continue only if a TextEdit result shows both words at the expected time.
3. Close search. In a new chat, give only the first word. Ask the agent to use Recall keyword search for one TextEdit screen result from the last five minutes. If it cannot apply all those filters, stop. Check the next word, app and time against the local result. Ignore matches from this guide or the chat.

### Instructions for your agent

Need help starting from a blank chat? Choose **Settings → AI Apps on This Mac → Save Instructions…**. Attach the text file to your agent’s chat and ask it to guide you. The file contains only setup and test steps. Saving it leaves your clipboard and connections alone. Keep passwords, tokens and connection links out of chat.

The agent should check for a working connection first. Leave custom or unreadable entries intact. Claude Code’s **Connect** leaves a different Recall entry alone unless you choose **Replace Entry**. For a new connection, review what you will share before confirming.

**Configured** means an entry exists. **Recent session** means the app started a session. Only the matching word, app and time verify this lookup. If a result is missing, check the selected client, start a fresh session and review **Hidden from AI**. You can keep using local search.

### Optional Terminal check for source installs

To check the TextEdit screen text in Terminal, run the first command. If you also spoke the phrase, use the second for the transcript.

```sh
recall search "purple harbor" --app TextEdit --since 30m
recall search "purple harbor" --kind audio --since 30m
```

### Try a time marker (optional)

While recording, open **Settings → Shortcuts → Context time marker**. Choose **Single Tap** or keep the **Double Tap** default. Recall remembers your choice. Turn on **Enable time marker for this launch** each time you want to use it after opening Recall. If you were still marking when Recall quit, it goes on by itself.

Read the message below the switch. If Recall needs to confirm this Mac is unlocked, leave it open through your next normal lock and unlock. It checks again automatically.

1. Quickly press and release Fn by itself once for **Single Tap** or twice for **Double Tap**. Look for **Marking** in the menu bar. If nothing happens or macOS uses Fn/Globe for another shortcut, choose **Start Marking** in Settings. If monitoring failed, choose **Retry Single-Tap Fn** or **Retry Double-Tap Fn** to check again.
2. In TextEdit, add a new line with a made-up phrase. Leave it visible for a few seconds. If microphone recording is on and you have consent, say a different phrase.
3. Repeat your Fn gesture or choose **Stop and Copy**. This copies a command with start and end times. Nothing is sent automatically. On eligible signed builds with image sharing and a video trial enabled, copying can save the whole overlapping video segment, including frames outside those times. Pausing later leaves saved video in your history.
4. If you have a [connected agent](../README.md#connect-an-ai-app), paste with Command-V. Check the times before sending. Ask which words it read on screen and which it heard. A connected agent may send retrieved content to its model provider.

A copied range proves only that you marked the time. If speech is still processing, retry the same range. AI apps don’t get pictures from Recall yet, only text. That comes with a later update. On eligible signed builds, a screen-text result does not prove an image came through. [Sharing an image](../README.md#request-a-still-or-close-up-from-codex) requires separate setup. Check the connected session in **Settings → AI Apps on This Mac → Manage Codex and Claude Desktop…** for a local hint if a frame is unavailable.

## 6. Check the deletion scope

Close the TextEdit window first. Open **Delete Recent** in the menu and review the choices. Skip this test if there is anything you want to keep in that period. It removes all activity in the selected range and can remove an entire overlapping recording.

Deletion can also remove older database upgrade backups outside the chosen interval.

Only on a disposable history, choose **Last 15 Minutes…** if it includes your sample and confirm. Search again from the Recall menu and look for the TextEdit result from that time. Other apps may still match the phrase.

On source installs, run `recall search "purple harbor" --app TextEdit` to check that the TextEdit hit is gone. Filtering by app keeps this page and the Terminal search out of the check.

## 7. Pause and quit

- **Pause Recording** stops all capture. **Resume Recording** starts it again.
- **Quit Recall** saves work and quits the app. Standalone text connections can keep answering.
- **Quit & Close AI Connections** also asks Recall’s registered helpers to stop. The chat apps stay open. On source installs, use `recall quit` in Terminal for this option.
- On builds with image sharing, choosing **Quit Recall** or updating ends screen image sessions. Reconnect to request more images. A saved full image grant still applies to the same setup and signed launcher.

## Next

- Connect an AI app: "AI apps and MCP" in [Features](FEATURES.md).
- Start at login: on for new installs. Turn it off in the welcome window or in **Settings… > Startup & Updates**.
- Remove Recall: follow [the steps in the README](../README.md#a-downloaded-copy).

### Source installs only

- Turn off Start at login from Terminal: `recall login-item disable`.
- Remove Recall: `scripts/uninstall.sh --dry-run`, to preview its effects first.
