# Less work for each window read

While the Mac is in use, Recall reads the front window every 2 seconds. In a 50,000-character window whose text changed, masking secrets took most of Recall's own time. Two rules took over half of it on ordinary text: a PIN or security code after its label, and a card number after its label.

- **Those two rules are skipped when their label can't be there.** Both need a label such as `pin`, `cvv`, `security code` or `card number` that doesn't start inside a word. One pass over the text looks for that.
- **When in doubt, the rules run.** They ignore case and allow invisible characters inside a label, so a few characters can stand in for a letter or hide in a word. `LabelCue.isPlain` lists the characters known to do neither. Any other character makes both rules run as before.
- **An unchanged window is compared, not hashed again.** The last snapshot is already in memory, and only a byte-for-byte copy counts as the same.
- **A huge text isn't counted in full before it's cut.** Text past the limit ends the walk, so it isn't kept for spotting repeats either.

What's asked of other apps, the order, and every privacy check stay the same. So does the saved text. The tests compare the masking with the same rules run on every text.

We didn't mask only the lines that changed. Some secrets span lines, so that could miss one.
