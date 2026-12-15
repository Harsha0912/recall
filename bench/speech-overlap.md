# Playback overlap in synthetic microphone input

Keep both originals. Neither the one-delay estimate nor transcript deletion is safe as a default. The estimate can erase wanted speech. A word repeated by a person can have the same timing and text as an echo.

From the checkout, set VOICES to the absolute path of the approved offline ElevenLabs fixture folder. The script checks the SHA-256 of included.wav, allowed.wav and control.wav before decoding. It uses Python's standard library and keeps the mixtures in memory. No playback, downloads or recognition are involved.

```sh
python3 -IB scripts/test_compare_speech_overlap.py
python3 -IB scripts/test_verify_audio_replay.py
taskpolicy -b nice -n 10 python3 -IB scripts/compare_speech_overlap.py "$VOICES"
```

The mic and playback tracks use the four one-second slots from the paired replay layout. The third clip stands in for another nearby talker. Each 750 ms speech window is scaled to RMS 0.025. The lyrics proxy adds a 220 Hz tone to speech. It does not test singing. The two routes stay separate. Only the simulated mic receives delayed playback. The direct route is unchanged by construction.

## What changed in the mic signal

The diagnostic estimates one lag from 0 to 150 ms by correlation at 1 ms steps, fits one gain, then subtracts that copy in memory. It sees the full four seconds. Error is the RMS difference from the known wanted mic waveform divided by that waveform's RMS. It combines residual playback and damage to wanted speech. It cannot count wrong-route words.

| Scene | Injected ms / gain | Estimated ms / gain | Original error | After estimate |
| --- | --- | --- | ---: | ---: |
| Mic alone | none | none | 0 | 0 |
| Quiet playback | 20 / 0.06 | 20 / 0.072 | 0.06 | 0.01198 |
| Loud playback | 140 / 1.2 | 140 / 1.1664 | 1.2 | 0.03362 |
| Reflection | 72 / 0.45 and 119 / 0.18 | 72 / 0.44 | 0.49154 | 0.18069 |
| Missing reference | 72 / 0.45 | none | 0.45 | 0.45 |
| Nearby speech included in target | 72 / 0.45 | 72 / 0.45 | 0.39437 | 0.00001 |
| Lyrics proxy | 72 / 0.45 | 72 / 0.4362 | 0.48310 | 0.01486 |
| Unrelated reference | none | 49 / −0.0415 | 0 | 0.04150 |
| Wanted signal identical to delayed playback | 72 / 0.45 | 72 / 1.45 | 0.45 | 1 |

Two runs on Python 3.15.2 agreed on signal results. Across the seven reference-present scenes the respective median filter CPU times were 173 and 180 ms, elapsed medians 330 and 281 ms, and whole-process peak memory 41.8 and 45.3 MiB. These are offline processing costs. Streaming latency, battery impact and playback effects remain unknown.

The separate constructed transcript control places eight matching IDs 90 ms after playback. Dropping matches within 150 ms leaves zero echoes under one interpretation and zero of eight genuine repetitions under the other. These are invented IDs. No speech was transcribed.

## Decision before a device trial

Apple voice processing needs a separate test of input and output routing, voice quality, levels and playback changes. A WebRTC AEC3 trial needs a permitted, time-aligned render reference and streaming measurements under drift and double talk. Neither ran here. The one-delay calculation cannot establish either implementation's performance. Keep an unavailable or disallowed reference out of processing. Preserve exclusions, pause boundaries and source attribution independently of any filter. Never rebuild a reference from excluded content.

For a separately authorized trial, compare untreated capture against each candidate with an independent local speaker and a headphone control. Check ordered recognition of at least 95% per route and zero wrong-route or excluded words on each controlled condition. Count genuine repeated words separately. Include interruptions, missing reference, room reflections, singing and nearby speech. Measure end-to-end latency, CPU, memory and playback changes. The offline results do not qualify a candidate for deployment.
