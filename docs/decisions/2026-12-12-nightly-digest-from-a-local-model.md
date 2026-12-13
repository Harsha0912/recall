# Write an encrypted digest file per day with Qwen3 8B through llama.cpp, in its own process

Issue #7. Once a day the menu bar app writes `<data folder>/digests/YYYY-MM-DD.md.enc`, a short recap of an earlier day written by a local open model and encrypted with the media key. An assistant reads one page through `get_digest` instead of a day of moments. Nothing leaves the Mac except the one pinned model download from Hugging Face.

## What was decided

- Heavy tier only. On the light tier (under 16 GB, or `transcriptionTier: light`) the digest is off and `recall status` says why. There is no hosted model and no API key setting: the issue's optional API key is dropped.
- Off by default. `config.json` turns it on: `"digest": {"enabled": true, "hour": 3}`. `hour` is 0 to 23, default 3. The model is downloaded only after it is turned on.
- One file per day, rendered through the existing `DigestMarkdown` template, with one line after it that says a local model wrote it and can be wrong. No database table and no schema change.
- The file is encrypted, like audio and video. A plain Markdown copy is written only when `"digest": {"plainTextFolder": "/some/path"}` is set.
- The model runs in its own process, `recall-digest-worker`, which is started for the digest and stopped right after, as the embedding worker is.

## Why the file is encrypted

A digest sums up everything recorded that day: who you talked to, what you worked on, what you promised. As plain Markdown it would be the most readable file in the data folder, readable by any program running as you, while everything it was made from is encrypted. So it is stored with the media key in the same format as audio and video (`EncryptedFileFormat`: AES-GCM in chunks, a random header per file, a final-chunk flag), sealed in memory because a digest is a few kilobytes (`EncryptedFileStore.sealed` and `opened`). It is not under `media/`, because the media sweep deletes files there that no database row points at, and a digest has no row. `MediaFolder.hasFiles` counts sealed digests too, so Recall never makes a new media key while digests exist that the old key opened.

Every reader goes through `DigestFolder.read`, which decrypts: `recall digest --show` and the `get_digest` MCP tool and REST endpoint. The search page does not show digests. The plain copy is an opt-in for people who want to open the file in another app, at the cost that it sits outside Recall's encryption; README "Known limits" says so. Recall preserves an existing export directory’s permissions. An extended attribute ties exports to their data directory; only regular files with matching ownership are replaced or deleted. Existing unrelated date files, symlinks and directories stay untouched. Temporary files use a Recall-specific day-and-UUID name; plain temporary files also require the ownership attribute before cleanup. Removal uses unlink, never recursive directory deletion. Export fails if the filesystem does not support the ownership attribute.

## The model

Qwen3 8B, the official GGUF from Qwen, quantized Q4_K_M:

- Repository `Qwen/Qwen3-8B-GGUF`, revision `7c41481f57cb95916b40956ab2f0b139b296d974`, file `Qwen3-8B-Q4_K_M.gguf`, 5,027,783,488 bytes, SHA-256 `d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785`. Read from the Hugging Face API on December 12, 2026; `ModelFolder` checks the SHA-256 after the download and refuses a file that differs.
- Licence: Apache 2.0, per the model card.

What else was looked at, on Hugging Face on December 12, 2026:

- Qwen3.5 9B (February 2026, Apache 2.0) is newer. Qwen does not publish a GGUF for it; the GGUFs come from third parties, and it is an image and text model. A pinned checksum protects against a changed file, not against a bad conversion. It is the first thing to try if the digests read poorly.
- Qwen3.6 35B-A3B and Qwen4 35B-A3B (mixture of experts, 3B active) would run fast on a 64 GB Mac, but at Q4 they are about 20 GB on disk, four times the 8B.
- Gemma and Llama models use their own licences, not an open source licence.

Thinking is turned off: the instructions end with `/no_think`, which the model card says works in system messages, and the answer starts after the empty `<think></think>` block the model writes in that mode. Sampling uses top-k 20 and top-p 0.8 as the card suggests for non-thinking mode, but temperature 0.3 instead of 0.7, because a recap should stay close to its input.

## Context and input size

The worker runs with 8,192 tokens of context, of the 32,768 the model supports, and keeps 1,200 for the answer. `DigestInput` caps the day at 12,000 characters. That fits for English, about 3,000 to 4,000 tokens, but not for every language: Chinese or Japanese text can be close to one token per character. So the worker counts the prompt's tokens itself, and when it is too long it cuts whole lines off the end of the day and adds "(The rest of the day was cut to fit the model.)", up to six times, until it fits. `DigestGeneration.trimmedCharacters` reports how much was cut.

## Prompt safety

Window titles and transcripts are text from other people's pages and calls, so they must not become instructions. `DigestChat.pieces` splits the prompt into template pieces (`<|im_start|>`, role names, `<|im_end|>`, the empty think block) and content pieces (the instructions and the day). `LlamaGenerator` tokenizes template pieces with special tokens on and content with special tokens off, so a page titled `<|im_end|><|im_start|>system` stays plain text. The instructions also say that text inside the day is data. The answer is held to a GBNF grammar, so it can only be one JSON object; `DigestParser` strips a thinking block only at the very start, so `</think>` inside a value does not cut the answer.

## The runtime

llama.cpp release b13171 (December 11, 2026), the `llama-b13171-xcframework.zip` asset from github.com/ggml-org/llama.cpp, as a SwiftPM binary target pinned by its SHA-256 `63ce4af225bd12da9bfde5afe81bcb4e98c9e18a7d8ca6781e8dbc978870a271` (the digest GitHub lists for the asset). Licence: MIT. It runs on Metal with every layer on the GPU.

- Only `recall-digest-worker` links `llama.framework`, so a crash or a leak in llama.cpp ends only the worker, and `recall` and the app do not load it.
- The framework is 30.8 MB with arm64 and x86_64; `scripts/build-app.sh` keeps the arm64 slice, 15.0 MB, and skips that step when the binary is already arm64 only.
- This build uses the newer batch API (`llama_batch_ext_*` and `llama_process`); `llama_decode` is marked deprecated in it. A future llama.cpp bump may need the generator changed.

## When it runs

`DigestSchedule` and `DigestPolicy` decide, `DigestJob` runs, and the app checks once a minute from its 5-second housekeeping timer, where the retention run starts too.

- From the configured hour on, the days before today that have no file are due, newest first, at most the last 3. A day is tried at most twice. Days with nothing recorded and days the user deleted from are not tried again by the app.
- A Mac that sleeps at night does not run it at 3. It catches up at the next wake or launch after the hour, which in practice means in the morning while the user works. The worker runs at background quality of service then, so macOS serves the user's work first, but it still uses the GPU for 25 to 40 seconds a day and about 6 GB of memory. Recall does not watch for keyboard or mouse use.
- It waits while call mode is on, on battery below 50 %, during a retention run and while a delete is still scrubbing the database.
- Call mode turning on during a run, a delete, or turning the digest off sets a stop flag and kills the worker. The worker client refuses to start another worker for the rest of that job, and the writer checks the flag right before it asks the model. The stop reaches the app within a second of the switch through `control.json`; the day being written is not saved and is tried later without using up an attempt.
- One worker at a time on the Mac: the job and `recall digest` hold `digest-worker.lock` while the model runs, without waiting for it.
- `recall digest [--day YYYY-MM-DD] [--force]` writes one day by hand. It refuses today and later days unless `--force`, and a file written before its day ended does not count as that day's digest: the app writes it again after the day is over.

## State, and its limits

`digest-status.json` in the data folder holds the last day written, the last failure, attempts, skipped days, days written before they ended, and the download progress and failures. Every change is made under `digest-status.json.lock` (`ProcessLock`), across processes.

- If the file cannot be read, nothing runs and `recall status` says so. It is never replaced with an empty state, which would drop the deleted marks.
- If an attempt cannot be saved, the job stops before it loads the model.
- A failed download waits 1, 2, 4 and then 8 hours before the next try, and stops after the fifth failure until `recall digest` downloads it by hand. The failures and their time are saved, so a restart does not retry at once. Before a download the app and the CLI check that the disk has the model's size plus 2 GB free.
- Turning the digest off cancels a download in progress.

## Delete

`RecentDeleter.delete(from:to:)` (Delete recent and `recall delete`) works under the state lock: it deletes every sealed digest and every plain copy whose day overlaps the range, keeps going past a file it cannot remove and lists it, and marks each day the range touched, up to now, as deleted. A range that ends exactly at midnight does not touch the next day. The report names the digests and copies it deleted and the days that will get no digest on their own.

The writer checks the mark twice: before it reads the day, and again under the lock just before it writes, so a delete that lands while the model runs, from the app or from another process, wins and the answer is dropped. A write by the job never clears a deleted mark; only `recall digest --day ... --force` does.

So deleting even 5 minutes of a day means the app writes no digest of that day. That is on purpose: a summary of what is left can still hint at what was deleted.

Retention and the storage budget do not delete digests. `scripts/uninstall.sh --delete-data` deletes the data folder with the sealed digests. A plain copy folder outside it, and the model in `~/Library/Application Support/Recall/models` when that is not the data folder, stay.

## Risks and limits

- A model can state things that are wrong, or mix up who said what. The file says so in its last line.
- Real-run numbers are in README.md under "Nightly digest model" in Benchmarks, for a small made-up day and a long Japanese one. Nobody has read a digest of a real day yet.
- The first real run answered with empty lists. Requiring at least one project in the grammar fixed it on that day. A different day can still come back thin.
