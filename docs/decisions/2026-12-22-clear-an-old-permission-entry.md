# Clear an old permission entry after Allow

macOS ties each Accessibility and Screen Recording entry to the signature of the app that got it. After Recall moves to a new signer, the old entry stays in the list with its switch on, but it doesn't count for the new copy. Turning it off and on doesn't help. Only removing it and adding Recall again does.

Recall can't tell that case from a switch that's off: both checks just say no. It doesn't need to, because either way the entry is no use to this copy.

After a click on **Allow**, Recall now:

1. Asks a fresh process of its own whether macOS allows this permission. A running app can keep hearing no about screen recording after it was turned on, so its own answer isn't enough. If the fresh process says yes, or gives no clear answer, nothing is cleared.
2. Runs `tccutil reset` for that one permission and its own bundle identifier.
3. Opens the list and the drag panel.

If clearing fails, the panel says to remove the old entry with **−** first. If Recall isn't sure the entry is useless, it doesn't say that: the panel shows the normal steps, or asks to open Recall from Finder. If macOS already allows it, the panel says to quit and reopen Recall.

- It never clears anything by itself, at launch, or from a temporary copy.
- Only a copy with a Developer ID signature clears. A test or source build has the same bundle identifier, so it could otherwise remove the entry that works for the installed copy. A copy marked test-only never clears, whatever its signature. Recall checks the copy on disk again at each click, in case it was replaced while running.
- It clears only when macOS opened Recall itself. Started from a terminal or a script, macOS may answer for that tool instead.
- It doesn't clear while another copy of Recall is running, and looks again right before clearing. It also stops if the panel or setup was closed.
- The microphone isn't cleared. macOS asks for it again on its own.
- Accessibility and Screen Recording are shared by all accounts on the Mac. If another account still runs a copy with the old signer, clearing ends its access too.

A window called **Allow access once more** explains the move. It shows when setup was finished in a copy without a Developer ID signature, this copy has one, and a permission that wasn't skipped is missing. The setup record notes the signature once that's settled. **Later** doesn't count as skipping, so the window comes back the next time Recall opens.
