# Accept a full-width colon or equals sign before a secret

Text typed with an East Asian keyboard often uses the full-width colon (U+FF1A) or equals sign (U+FF1D). A line such as `password：hunter2`, `PIN：4821` or `api_key＝<random value>` was saved as written, because every assignment rule accepted only the ASCII `:` and `=`. The quick check that skips assignment rules on text with no `:` or `=` also looked for ASCII only.

## What we chose

- One shared pattern, `RedactionRule.assignmentSign`, matches `:`, `=`, `：` and `＝`. The password assignment, key or token assignment, PIN and card number rules use it.
- The PIN and card number rules also accept `：` after "is" or "was", as they already accepted `:`.
- `Redactor.containsAssignmentSign` replaces the ASCII-only quick check. It still reads the UTF-8 bytes once and stops at the first sign.
- The value after the sign is matched exactly as after an ASCII sign. Masks, carried secrets and the order of rules do not change.

## What it costs

- A full-width comma or semicolon does not end a password value, so the rest of the line after the value is masked, the same as text after an ASCII comma with no space. This hides more, never less.
- Other full-width forms are not covered: the small colon (U+FE55), full-width quotes, full-width digits after a PIN label, and labels written in other scripts.
- Stored text is not masked again. Text leaving Recall is redacted again on the way out, so older text reaches Claude masked.

## Where to look

- `Sources/RecallCore/RedactionRule+BuiltIn.swift`, `Sources/RecallCore/RedactionRule+Passwords.swift`, `Sources/RecallCore/Redactor.swift`
- `Tests/RecallCoreTests/FullWidthAssignmentTests.swift`
- `Tests/RecallCoreTests/RedactorPerformanceTests.swift`: hostile inputs with full-width signs
