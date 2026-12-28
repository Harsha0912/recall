# Less work for each window read

While the Mac is in use, Recall reads the front window every 2 seconds. On December 22, in a 50,000-character window whose text changed, masking secrets took most of Recall's own time. Two rules took over half of that on ordinary text. It hasn't been measured again since. The two rules: a PIN or security code after its label, and a card number after its label.

- **Those two rules are skipped when their label can't be there.** Both need a label such as `pin`, `cvv`, `security code` or `card number` that doesn't start inside a word. A quick look through the text, once for each rule, finds that out.
- **When in doubt, the rules run.** They ignore case and allow invisible characters inside a label, so a few characters can stand in for a letter or hide in a word. `LabelCue.isPlain` lists the characters known to do neither. Any other character makes both rules run as before.
- **An unchanged window is compared, not hashed again.** The last snapshot is already in memory, and only a byte-for-byte copy skips the hash. Any other window is hashed as before.
- **A huge text isn't counted in full before it's cut.** That doesn't hold for text areas such as editors, where Recall looks for the newest part and still counts.

What's asked of other apps, the order, and every privacy check stay the same. So does the saved text. The tests compare the masking with the same rules run on every text.

We didn't mask only the lines that changed. Some secrets span lines, so that could miss one.
