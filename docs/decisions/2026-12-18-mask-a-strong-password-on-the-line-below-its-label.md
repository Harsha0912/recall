# Mask a strong password on the line below its label

A password manager or a settings page often shows the label on one line and the value on the next. `password:` followed by a line break and a generated value was saved as written, because the password assignment rule never crossed a line break. It stopped there on purpose: `Password:` on a sign-in form used to mask the first word of the next line.

## What we chose

- The password assignment rule now also reads the line below the label, when the label's sign (`:`, `=`, `：` or `＝`) ends its line and exactly one line break (`\n` or `\r\n`) follows.
- That line must hold one value and nothing else: 12 to 64 characters with no space in them, with up to 40 spaces, tabs or zero-width characters before it and spaces or tabs after it.
- The value must pass `SecretChecks.looksLikeStrongPassword`: at least 3 bits of entropy per character, and either a digit together with two other kinds of character (lowercase, uppercase, symbol), or at least 3 characters each of two of lowercase, uppercase and digits.
- A line that starts with its own name and sign, such as `region=...` or `https://...`, is left to the rules for that line.
- Only the value is masked and reported as the secret, so the label, the line break and the indent stay, and the value stays masked when the label scrolls away.
- It is one more branch of the existing pattern, not a new rule, so text is still scanned once and text with no assignment sign is still skipped. Values on the label's own line match exactly as before.

## What it costs

- A weak or short password below its label is still saved: a plain word, a title-case word, words joined by hyphens or underscores, or anything under 12 characters. Masking those would hide headings, hints and the next label on every form.
- Some ordinary text is masked: three or more capitalised words run together, a word followed by a number such as a month and year, or an address with digits in it, when it sits alone right below a password label.
- A value below a blank line, a quoted value on the next line, and a value that itself starts with a name and a sign are not covered.
- "It never crosses a line break" in the 2026-11-28 entry "More password and token shapes" of `DECISIONS.md` now has this one exception.
- Stored text is not masked again. Text leaving Recall is redacted again on the way out.

## Where to look

- `Sources/RecallCore/RedactionRule+Passwords.swift`: `passwordAssignment`, `strongValueOnTheNextLine`
- `Sources/RecallCore/SecretChecks.swift`: `looksLikeStrongPassword`
- `Tests/RecallCoreTests/PasswordOnTheNextLineTests.swift`
- `Tests/RecallCoreTests/PasswordAndURLSecretTests.swift`: `passwordLabelWithNothingAfterItLeavesTheNextLineAlone` still guards the sign-in form
- `Tests/RecallCoreTests/RedactorPerformanceTests.swift`: hostile inputs with a label at the end of a line
