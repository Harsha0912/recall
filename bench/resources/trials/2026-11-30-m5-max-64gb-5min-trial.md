# Recall resource run: 2026-11-30-m5-max-64gb-5min-trial.csv

Short trial (5.0 minutes). Use it to check the tool, not as README numbers. Those need a run of an hour.

## Conditions

- Machine: Apple M5 Max (Mac17,6), 64 GB, 18 cores, macOS 26.5.1 (25F80)
- Displays: 1: Color LCD 2056 x 1329 @ 120.00Hz (4112 x 2658 pixels)
- App: /Users/harsha/dev/recall/.worktrees/m2-contracts/build/Recall.app, version 0.1.0 (build 0.1.0), pid 90406, up to 1 processes in its tree
- Data folder: /Users/harsha/Recall
- Samples: 30 over 5.0 minutes, every 10.0 s
- Note: Short 5 minute trial of the tool, not README numbers. The Mac was busy: several coding agents and builds were running, and a second RecallApp from an integration test (not measured). The Mac was unplugged just before the run, so it ran on battery from 100%. The note typed at the start wrongly said AC power and was corrected afterwards.
- Start (2026-11-30T03:37:27+00:00): Battery Power, battery 100% discharging, power mode low power, thermal ok, Screenpipe not running
  - recall status: Data folder:   /Users/harsha/Recall
  - recall status: Moments saved: 2455
  - recall status: Transcripts:   0 segments
  - recall status: Switches:      recording, call mode off, visual record on
  - recall status: Recall app:    recording, pid 90406, version 0.1.0, reported 0 s ago
  - recall status:   Permissions: Accessibility yes, Screen Recording granted, Microphone granted
  - recall status:   Screen text: recording, 2455 moments
  - recall status:   Audio: not built yet
  - recall status:   Visual record: not built yet
  - recall status:   Local server: not built yet
  - recall status: This terminal: Accessibility yes
- End (2026-11-30T03:42:28+00:00): Battery Power, battery 100% discharging, power mode low power, thermal ok, Screenpipe not running
  - recall status: Data folder:   /Users/harsha/Recall
  - recall status: Moments saved: 2477
  - recall status: Transcripts:   0 segments
  - recall status: Switches:      recording, call mode off, visual record on
  - recall status: Recall app:    recording, pid 90406, version 0.1.0, reported 1 s ago
  - recall status:   Permissions: Accessibility yes, Screen Recording granted, Microphone granted
  - recall status:   Screen text: recording, 2477 moments
  - recall status:   Audio: not built yet
  - recall status:   Visual record: not built yet
  - recall status:   Local server: not built yet
  - recall status: This terminal: Accessibility yes

Average CPU under 10% of one core: yes, average 1.49% of one core.

## CPU and memory

100% of one core means one core busy all the time. "All cores" divides by the 18 cores, so 100% there means the whole chip was busy.

| Measure | Average | Median | p95 | Max |
| --- | --- | --- | --- | --- |
| App CPU, % of one core | 1.49 | 1.50 | 1.81 | 2.09 |
| App CPU, % of all cores | 0.083 | 0.083 | 0.101 | 0.116 |
| App physical footprint, MB | 17.3 | 17.3 | 17.4 | 17.4 |
| App resident memory (RSS), MB | 66.0 | 66.0 | 66.0 | 66.1 |
| App threads | 5 | 5 | 5 | 5 |
| App energy, W (macOS estimate) | 0.013 | 0.013 | 0.019 | 0.020 |
| Whole Mac CPU, % of all cores | 14.6 | 12.9 | 31.3 | 40.7 |
| Whole Mac GPU busy, % | 10 | 0 | 82 | 85 |
| This script's CPU, % of one core | 0.68 | 0.67 | 0.80 | 0.81 |

## Disk

Data folder 23.2 MB at the first sample, 25.3 MB at the last.

| Kind | MB per hour |
| --- | --- |
| total | 26.8 |
| database | 26.9 |
| audio | 0.0 |
| video | 0.0 |
| other | 0.0 |

## Battery

- Drain: 1080 mAh per hour, 0.0% per hour
- Average power out of the battery: 13.69 W
- This is the whole Mac's drain, not Recall's share. To get Recall's share, run --baseline under the same conditions with Recall quit, then --compare.
- Percent comes from pmset in whole numbers, so on a short run it is coarse. mAh is finer.

## README row

Paste into the table under "CPU, memory, battery and disk". This run fills the capturing column. Take the idle column from a run while nobody uses the Mac.

```
| M5 Max, 64 GB | heavy | TBD | 1.5% of one core (p95 1.8%) | 17 MB (peak 17) | 26.8 MB |
```

Battery for the same run, whole Mac: 0.0% and 1080 mAh per hour.
