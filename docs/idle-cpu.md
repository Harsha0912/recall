# Check idle CPU offline

Run `python3 scripts/verify_idle_cpu.py RUN.csv` with a local fixture and its matching `RUN.json` from the resource sampler. The command reads those two files and prints aggregate JSON. It does not sample the Mac. Run `python3 -B scripts/test_verify_idle_cpu.py` for synthetic checks.

The ordinary sampler can report duration, interval-weighted average and peak CPU for the app and workers it observed. Short-lived workers between samples can escape measurement. The sampler lacks continuous idle, capture mode and revision evidence, so its result stays `incomplete`. Notes and filenames cannot establish those facts. Keep the five hottest stacks as separate evidence.

Controlled synthetic fixtures add three CSV fields to each interval. A future runner must supply them from observations covering the entire interval. Never fill them in by hand on a measured run.

| Field | Required value |
| --- | --- |
| idle | `true` throughout |
| capture_mode | `screen-only` or `mic+screen`, constant throughout the file |
| build | A single lowercase Git revision of 7 to 40 hex digits |

Use a finished app run with a stable PID, version and positive integer CPU core count. Each CPU reading must fit within 100% per core plus half the sampler's 0.01 percentage point rounding unit. Schedule one row every 1 to 10 seconds. The run must include every planned interval. Each interval and elapsed time must fit a common timeline within their rounding bounds of 0.005 and 0.05 seconds respectively. Elapsed time must stay within half a second of schedule. Both the sum of recorded intervals and the last elapsed time must reach the duration threshold. UTC offsets must agree within the sampler's one-second timestamp precision. Start and end metadata may bracket the sample by up to one interval on either side. Rounded times that disagree leave the result incomplete.

A complete run of at least 180 seconds supports comparison. Only a complete run of at least 600 seconds with the interval-weighted mean of recorded `app_cpu_pct_one_core` values below 1 earns `pass` and exit code 0. Every other outcome exits 1. A synthetic pass tests the calculation only.
