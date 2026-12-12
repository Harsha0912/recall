# Write a nightly digest file per day with Qwen3 8B through llama.cpp, in its own process

Issue #7. Each night the menu bar app writes `<data folder>/digests/YYYY-MM-DD.md`, a short recap of the day before, written by a local open model. An assistant can read one page instead of a day of moments. Nothing leaves the Mac except the one pinned model download from Hugging Face.

## What was decided

- Heavy tier only. On the light tier (under 16 GB, or `transcriptionTier: light`) the digest is off and `recall status` says why. There is no hosted model and no API key setting: the issue's optional API key is dropped.
- Off by default. `config.json` turns it on: `"digest": {"enabled": true, "hour": 3}`. `hour` is 0 to 23, default 3. The model is downloaded only after it is turned on.
- Output is one Markdown file per day, rendered through kanjali17's `DigestMarkdown` template, with one line after it that says a local model wrote it and can be wrong. No database table and no schema change.
- The model runs in its own process, `recall-digest-worker`, which the app starts for the digest and stops right after, as the embedding worker does.

## The model

Qwen3 8B, the official GGUF from Qwen, quantized Q4_K_M:

- Repository `Qwen/Qwen3-8B-GGUF`, revision `7c41481f57cb95916b40956ab2f0b139b296d974`, file `Qwen3-8B-Q4_K_M.gguf`, 5,027,783,488 bytes, SHA-256 `d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785`. Read from the Hugging Face API on December 12, 2026; `ModelFolder` checks the SHA-256 after the download and refuses a file that differs.
- Licence: Apache 2.0, per the model card. It allows this use, including shipping a download step in an MIT app.

What else was looked at, on Hugging Face on December 12, 2026:

- Qwen3.5 9B (February 2026, Apache 2.0) is newer and probably writes better summaries. Qwen does not publish a GGUF for it; the GGUFs come from third parties (lmstudio-community, unsloth, bartowski), and it is an image and text model. A pinned checksum protects against a changed file, not against a bad conversion. A first-party file was worth more here than a newer model nobody on this project has compared on a real day. It is the first thing to try if the digests read poorly.
- Qwen3.6 35B-A3B and Qwen4 35B-A3B (mixture of experts, 3B active) would run fast on a 64 GB Mac, but at Q4 they are about 20 GB on disk, four times the 8B. That goes against "don't flood the disk" for a once-a-night job.
- Gemma and Llama models use their own licences, not an open source licence.

Thinking is turned off: the request ends with `/no_think`, as the model card shows, and the answer starts after the empty `<think></think>` block the model writes in that mode. The context is 8,192 tokens of the 32,768 the model supports, enough for 12,000 characters of input and a 1,200-token answer. Sampling uses top-k 20 and top-p 0.8 as the card suggests for non-thinking mode, but temperature 0.3 instead of 0.7, because a recap should stay close to its input.

## The runtime

llama.cpp release b13171 (December 11, 2026), the `llama-b13171-xcframework.zip` asset from github.com/ggml-org/llama.cpp, as a SwiftPM binary target pinned by its SHA-256 `63ce4af225bd12da9bfde5afe81bcb4e98c9e18a7d8ca6781e8dbc978870a271` (the same digest GitHub lists for the asset). Licence: MIT. It runs on Metal with every layer on the GPU.

- Only `recall-digest-worker` links `llama.framework`. `recall` and `RecallApp` do not, so starting them does not load it, and a crash or a leak in llama.cpp ends only the worker.
- The macOS framework is 30.8 MB as shipped (arm64 and x86_64). `scripts/build-app.sh` keeps only the arm64 slice, 15.0 MB, because Recall runs on Apple Silicon only.
- This build uses the newer batch API (`llama_batch_ext_*` and `llama_process`); `llama_decode` and `llama_batch_get_one` are marked deprecated in it. A future llama.cpp bump may need the generator changed.

## How a digest is made

1. `DigestWriter` (RecallKit) reads that day's moments and transcript segments with text from `recall.db`. A day with neither writes nothing and never starts the model.
2. `DigestInput` turns them into at most 12,000 characters: by hour, each app with its window titles once, then up to 12 lines said in that hour, 240 characters each. Screen text is not sent, only app names, window titles and transcripts.
3. `DigestRequest` adds the instructions and a GBNF grammar, so the model can only answer with one JSON object of the four template parts, with one to six projects, at most six items in the other lists, and 400 characters a string.
4. `WorkerDigestGenerator` sends the request to `recall-digest-worker` over standard input as one JSON line and reads one JSON line back. The worker loads the model on the first request, keeps it for the other days of the same run, and exits when the app closes its input, or when the app dies (`ParentWatch`).
5. `DigestParser` reads the JSON. Anything else fails with a plain reason, for example "The model's answer could not be used: its JSON was cut off or broken. No file was written." An answer that stopped at the token limit says it was cut off. Missing parts become "Nothing to note." Lines are flattened, capped, and cannot start a Markdown heading.
6. `DigestFolder` writes the file to a hidden temporary name with mode 0600 inside a 0700 folder, then renames it into place, so a file that exists is complete. An existing file is not rewritten unless `--force`.

## When it runs

`DigestSchedule` and `DigestPolicy` decide, `DigestJob` runs, and the app checks once a minute from its 5-second housekeeping timer, the same place the retention run is started.

- From the configured hour on, the days before today that have no file are due, newest first, at most the last 3. After a sleep through the hour, the next wake or launch catches up.
- A day is tried at most twice. A day with nothing recorded, or a day the user deleted from, is not tried again by the app.
- It waits while call mode is on, on battery below 50 %, during a retention run and while a delete is still scrubbing the database. If call mode turns on while the model runs, the app kills the worker; that day is tried again later and the attempt does not count.
- The worker runs at background quality of service, so macOS gives the user's own work the CPU, GPU and disk first. Recall does not watch for keyboard or mouse use: reading idle time without a permission prompt was not worth it for a job that runs at 3 in the night.
- `recall digest [--day YYYY-MM-DD] [--force]` writes one day by hand, ignoring the battery and the hour but not call mode or the tier.

State lives in `digest-status.json` in the data folder (last day written, last failure, attempts, skipped days, download progress), for `recall status` and the schedule.

## Delete

`RecentDeleter.delete(from:to:)`, used by the menu's Delete recent and `recall delete`, now also deletes every digest file whose day overlaps the range, and the report says "Also deleted the digest for ...". It also marks each day the range touched, up to now, as deleted by the user, so the app never writes a digest for that day on its own, even from the text that is left. `recall digest --day ... --force` can still write it by hand. Retention and the storage budget do not delete digests: they remove old media, or old text only when the user allowed it, and a digest is a few kilobytes.

`scripts/uninstall.sh --delete-data` deletes the whole data folder, digests included (tested). The model is in `~/Library/Application Support/Recall/models` like the embedding models, so it goes with `--delete-data` only when that is the data folder.

## Risks and limits

- The digest files are plain Markdown, not encrypted like `recall.db` and the media. Any program running as the user can read them. They hold a summary of window titles and calls.
- A model can state things that are wrong, or mix up who said what. The file says so in its last line.
- Real-run numbers are in README.md under "Nightly digest model" in Benchmarks: about 12 to 15 seconds and 6.4 GB resident (1.5 GB footprint) for a small made-up day on an M5 Max. Only that day was run; nobody has read a digest of a real day yet, and a busy day near the input cap was not timed.
- The first real run answered with empty lists. Requiring at least one project in the grammar and allowing no newlines between JSON tokens fixed it on that day. A different day can still come back thin.
