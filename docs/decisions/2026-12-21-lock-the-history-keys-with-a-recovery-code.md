# Lock the history keys with a random recovery code

The database key and the media key exist only in this Mac's login Keychain. Without the full backup, Recall never copies them anywhere. So without a backup of that Keychain, such as Time Machine, a lost Mac makes the video and audio already on Google Drive unreadable. A full backup needs a way to carry both keys to a new Mac.

`RecoveryKeys` puts both keys in one small file that only a recovery code opens. `RecoveryCode` is 128 random bits written as seven groups of four letters and numbers. Recall makes that file only when someone turns the full backup on. It goes to their Google Drive with the backup, and `full-backup.json` keeps a copy on this Mac.

## Choices

- **A generated code, not a passphrase.** Whoever holds the locked file can guess offline for as long as they like. People pick guessable passphrases. Nobody can try 2^128 codes, so the lock needs no slow password hashing, only HKDF-SHA256 with a fresh salt.
- **The existing keys, not new ones.** Files already on Drive open with the same media key, so nothing needs encrypting or uploading again.
- **Crockford's alphabet.** It leaves out I, L, O and U. Typing O, I or L still works. Case, spaces and dashes do not matter. A 12-bit check catches a typing mistake before any file is opened, missing about 1 in 4,096.
- **Damage and a wrong code are different errors.** The file ends with a SHA-256 of its own bytes, so a cut or damaged file says so instead of blaming the code. The checksum covers the readable header and the encrypted keys. Anyone can recompute it, so it finds accidents, not tampering. AES-GCM is what proves the file was made with the code.
- **The file names its keys without the code.** A 16-byte fingerprint, derived one way from both keys, sits outside the lock. It keeps one Mac's backups apart from another's. A match shows only which keys the file claims to hold, not that the current code opens it. Whoever stores the file has to compare all of it with the one this Mac last made. The keys are random, so the fingerprint gives nothing to guess from.
- **Neither type prints its secret.** String conversion, `dump` and every error leave out the code and the keys.

## What it costs

Losing both the Mac and the code loses the history. There is no reset.

A new code locks a new file, but it does not change the keys inside. Someone who kept an old file and its old code can still open copies of the history. Changing the keys would mean encrypting everything again.

Code: `Sources/RecallStorage/RecoveryCode.swift`, `Sources/RecallStorage/RecoveryKeys.swift`. Tests: `Tests/RecallStorageTests/RecoveryKeysTests.swift`, which includes a code and a file made by a separate implementation so a later version cannot quietly change the format.
