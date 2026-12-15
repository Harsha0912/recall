# Mask the number after a PIN, security code or card number label

"my PIN is 4815" was saved as written, because no rule knew the words PIN, security code or card number. "password is 4111 1111 1111 1111" masked only "4111", because the password sentence rule ran before the card rule and masks one word.

## What we chose

- Two new rules in `RedactionRule+Passwords.swift`. `pinSentence` (mask `[REDACTED:pin]`) follows "PIN", "PIN code", "PIN number", "security code", "CVV", "CVC" or "CSC". `cardNumberSentence` (mask `[REDACTED:card]`) follows "card number". Case does not matter, the label may have a prefix such as `SIM_PIN`, and a zero-width character inside the label does not hide it.
- The label must be joined to the number by "is", "was", "'s", ":" or "=". The number is a run of digit groups or digit words ("four eight one five"), split by spaces, dots, commas or hyphens, with at least 3 digits in all.
- The password sentence and flag rules now take the digit groups that follow their first word, so a card after "password is" or `--password` is masked whole as a password. The card rule stays last: run first, it would leave the rest of a password such as `4111111111111111Zq!` visible.
- The password sentence rule also masks digit groups and digit words that follow its first word, so "my password is 4815 1623 2342" is masked whole.

## What it costs

- "pin 4815" with no "is" or ":" is not masked. Allowing a bare space would also catch "pin 300 photos". Text like "the pin is 300 mm long" is masked, which is the safe side.
- The password sentence rule still masks one word when the next words have letters, so "my password is correct horse battery" keeps "horse battery". Masking to the end of the line would hide whole transcript segments of ordinary speech.
- Stored screen text and transcripts are not masked again. MCP answers are redacted on the way out, so old text reaches Claude masked, but it stays unmasked in the database and in the app until it is deleted.
- A PIN read out across two transcript segments is not covered here.

## Where to look

- `Sources/RecallCore/RedactionRule+Passwords.swift`, `Sources/RecallCore/RedactionRule+BuiltIn.swift`, `SecretChecks.digitCount`
- `Tests/RecallCoreTests/RedactionCoverageTests.swift`: `masksNumbersAfterAPINOrCardLabel`, `leavesPinAndCardWordsWithoutANumberAlone`
- `Tests/RecallCoreTests/RedactorTests.swift`: `masksEveryGroupOfANumberAfterAPasswordCue`
- `Tests/RecallCoreTests/RedactorPerformanceTests.swift`: new hostile inputs for each new cue
