# Skip repeated text without breaking a mask

December 22, 2026

Recall saves a text once when a window shows it several times. Repeats are now skipped with masking in mind.

- Repeated text is still saved once.
- A repeated row comes back only when a mask needs it: a label right above a secret, the first or last line of a key next to that key, or a box of digits in a complete card number.
- Boxes of digits count only when their sizes match a real card layout and the number passes the card check. Ordinary numbers in boxes of the same sizes can pass by chance, and are then masked, sometimes with a number next to them. The same already happens when none of them repeats.
- A value under a repeated label such as "Password:" is masked by the same rules as one under its first label. That includes ordinary values that look random.
- The first line of a key comes back only with its last line, or when only key lines follow, so it does not hide the rest of a window.
- A text inside a link or heading with the same title isn't a repeat.
