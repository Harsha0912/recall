# Finish every window read the same way

December 22, 2026

A window read can end before the window does: at 50,000 characters, at 4,000 parts, after half a second, or below 60 levels. An app can also fail to answer for one part. However a read ends, the text is now finished the same way before it is masked.

- However a read ends early, the last row is left out: the row that was cut, or the last complete one when it isn't known what came next. A row over 1,000 characters is shortened instead, at a place where masking gives the same result with and without the text that follows.
- Rows next to the end that look like the start of a card number, or like lines of a key, are left out too. The same goes for both sides of a part that didn't answer, and for a row right after one that looks like a password or a command option.
- Rows of up to 1,000 characters are kept whole or dropped whole, because shortening one can take away what a masking rule needs.
- When a dropped row takes part in masking the next one, the next one is dropped with it.
- Up to six digits of a card number can stay, as on a receipt.
- When every part answered and no limit was reached, the text is the same as before. No extra questions are asked of other apps, and password fields are still never read.
