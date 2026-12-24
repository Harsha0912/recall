# Resource measurement

Recall runs all day, so it has to be cheap. `scripts/measure-resources.sh` watches the running app and writes down how much CPU, memory, battery and disk it uses. The README's table "CPU, memory, battery and disk" gets its numbers from here (issue #11). Our target is under about 10% of one CPU core on average.

It uses only what macOS gives any program run by the same user. No sudo, no password, nothing to install. It reads numbers and never quits, starts or signals Recall, Screenpipe or anything else.

## Before the one-hour run

A run is only worth putting in the README if someone else could repeat it. Do this first:

1. Quit Screenpipe yourself. The script never touches it, it only notes whether it was running. Screenpipe records the screen too and uses a lot of CPU, so it would hide Recall's cost in the whole-Mac and battery numbers.
2. Quit other heavy apps: Docker, virtual machines, builds, games, anything with a spinning fan. Keep the apps you normally work in.
3. Decide on battery or AC. Battery drain can only be measured unplugged, for the whole run. Charge to about 90% first, then unplug. On AC the summary says battery drain cannot be measured, which is correct, not a bug.
4. Leave screen brightness where it is for the whole run and for the baseline. The display is often the biggest battery cost on the Mac.
5. Start Recall yourself (`open build/Recall.app`) and check the menu says "Recording".
6. Use the Mac normally for the hour. That is what Recall will see in real life. Do not let it sleep.

## Run it

```sh
scripts/measure-resources.sh --note "battery, Slack and Safari open, Screenpipe quit"
```

That measures the one running RecallApp for 60 minutes, sampling every 10 seconds, and writes `bench/resources/<date>-<machine>.csv` with a `.json` and an `.md` next to it. The summary is also printed at the end. Ctrl-C stops early and still writes the summary.

If more than one RecallApp is running, the script stops and asks you to pick one with `--pid`. Other options:

```sh
scripts/measure-resources.sh --minutes 5 --interval 10     # a quick trial
scripts/measure-resources.sh --pid 12345                   # a specific process and its children
scripts/measure-resources.sh --app-path build/Recall.app   # the running app from this bundle
scripts/measure-resources.sh --data-dir ~/Recall           # where the app saves (default RECALL_DATA_DIR, then ~/Recall)
scripts/measure-resources.sh --out bench/resources/air.csv # choose the file name
scripts/measure-resources.sh --summarize RUN.csv           # rewrite RUN.md from RUN.csv
scripts/measure-resources.sh --help
```

## Recall's share of the battery

The battery numbers are for the whole Mac: the screen, Wi-Fi, your browser and Recall together. The battery cannot tell you which app used what. To get Recall's share, measure the Mac twice under the same conditions, once with Recall and once without, and subtract.

1. Do the one-hour run above, on battery.
2. Quit Recall from its menu. Keep the same apps open, the same brightness and the same kind of work.
3. Run the baseline. It samples everything except the app:

   ```sh
   scripts/measure-resources.sh --baseline --note "battery, same apps, Recall quit"
   ```

4. Compare the two:

   ```sh
   scripts/measure-resources.sh --compare bench/resources/RUN.csv bench/resources/RUN-baseline.csv
   ```

   The "A minus B" column is the estimate of what Recall costs. Two hours of real use never have exactly the same background work, so a difference of a few tenths of a watt is noise. If RecallApp is still running when you start a baseline, the script warns you and the summary says the baseline is not clean.

The CPU and memory numbers do not need a baseline. They are measured for Recall's own processes.

## What you get

Each run writes three files with the same name:

- `.csv`, one row per sample. Open it in Numbers or any spreadsheet.
- `.json`, the conditions at the start and at the end: time, Mac model and memory, macOS version, power source, battery, power mode, thermal state, whether Screenpipe ran, the app's path and version, displays, your note, and the output of `recall status` from inside the app bundle (it only reads; if it is missing or fails, the run goes on).
- `.md`, the summary: average, median, 95th percentile and maximum for CPU and memory, disk MB per hour by kind, battery drain when on battery, the conditions, one line saying whether average CPU was under 10% of one core, and a row to paste into the README table.

### CSV columns

| Column | What it is |
| --- | --- |
| `time_utc` | when the sample was taken |
| `elapsed_s` | seconds since the run started |
| `interval_s` | seconds this row covers, about the `--interval` |
| `app_processes` | processes in the app's tree: the app plus any helpers it started, such as a model runner |
| `app_cpu_pct_one_core` | CPU used by the tree during the interval. 100 means one core busy the whole time, so it can go above 100 |
| `app_cpu_pct_all_cores` | the same divided by the number of cores. 100 means the whole chip was busy |
| `app_rss_mb` | resident memory (RSS) of the tree, in MB. Includes shared system libraries, so it looks bigger than it is |
| `app_footprint_mb` | physical footprint of the tree, in MB. This is Activity Monitor's Memory column and the better memory number |
| `app_threads` | threads in the tree |
| `app_energy_w` | macOS's own estimate of the tree's power, in watts. An estimate from the kernel, not a meter |
| `system_cpu_pct_all_cores` | how busy the whole Mac was, as a percent of all cores. Explains outliers |
| `gpu_util_pct` | how busy the GPU was, whole Mac. Recall does no GPU work, so a high value means something else ran |
| `thermal` | `ok`, or the speed limit macOS set when the Mac got hot |
| `screenpipe_running` | whether a process named like "screenpipe" was running |
| `power_source` | `AC Power` or `Battery Power`, from `pmset -g batt`. `unknown` when it gave no answer |
| `battery_pct`, `battery_state` | percent and state (charging, discharging, charged) from `pmset -g batt` |
| `battery_mah` | charge left in mAh (`AppleRawCurrentCapacity` from `ioreg -rn AppleSmartBattery`) |
| `battery_voltage_mv`, `battery_amperage_ma` | battery voltage and current. Current is negative while the battery drains |
| `battery_discharge_w` | voltage times current, in watts, positive while draining. This is the whole Mac's power on battery |
| `disk_total_mb` | size of the data folder on disk |
| `disk_database_mb` | `recall.db` and its `-wal` and `-shm` files |
| `disk_audio_mb`, `disk_video_mb` | `media/audio` and `media/video` |
| `disk_other_mb` | everything else in the data folder |
| `sampler_cpu_pct` | CPU used by this script and the commands it runs, percent of one core |

## How each number is measured, and its limits

**CPU.** The kernel keeps a running total of CPU time for every process. The script reads it at each sample with `proc_pid_rusage` and divides the increase by the seconds in between. It does not use the `%CPU` column of `ps`, which is a decaying average over the last minute or so, or the first sample of `top`, which counts from when the process started. A helper process that exits between two samples takes its last few seconds of CPU with it, so very short helpers are slightly under-counted.

**The average.** Each sample counts in proportion to the seconds it covers, so the average is the total CPU seconds divided by the total time. The median is the middle sample. p95 is the sample that 95% of samples are at or below, using the nearest-rank rule, so with 360 samples it is the 342nd smallest.

**Memory.** Physical footprint comes from the same kernel call. It counts memory the process owns, including GPU memory, and leaves out file pages the system can drop. Memory that a system service holds for the app, such as the Neural Engine's, is in nobody's footprint. RSS comes from `proc_pidinfo` and counts shared libraries in full, so it is always larger. The README table uses footprint.

**App energy.** `ri_energy_nj` from `proc_pid_rusage`, the kernel's estimate of the energy the process used, turned into watts. Good for spotting a change between two builds. It is not a reading from the battery, and it is not the same as `top`'s POWER column, a relative score with no unit, which we do not record because asking `top` costs about 0.8 s of CPU each time.

**Whole Mac CPU.** `host_statistics` counts how many clock ticks every core spent busy or idle. The script uses the change between two samples.

**GPU.** `Device Utilization %` from `ioreg -c IOAccelerator`, the same number Activity Monitor's GPU history shows.

**Battery.** `pmset -g batt` gives the power source and a whole-number percent. `ioreg -rn AppleSmartBattery` gives the charge in mAh, the voltage and the current. Drain per hour is the change in mAh (and percent) from the first sample to the last, scaled to an hour. Average power is the average of voltage times current over the samples. Percent moves in whole steps, so on short runs use mAh. The battery gauge refreshes its fields about once a minute, so several samples in a row repeat the same values, and the mAh reading can even tick up by a few mAh between refreshes. Over an hour that evens out; over 5 minutes it does not. All of it is the whole Mac. On AC the summary says drain cannot be measured and lists the battery fields it would have used.

**Disk.** `du -sk` on the data folder and its parts, at every sample. It reads sizes, never file contents. MB per hour is the change from the first sample to the last, scaled to an hour. The split follows the app's layout: database files at the top, `media/audio`, `media/video`, and the rest. A database that writes in bursts can look flat for a few minutes and then jump, which is one more reason for a full hour.

**The script's own cost.** Every sample also records how much CPU the script and the commands it ran (`pmset`, `ioreg`, `du`, `pgrep`) used. It stays out of the app's numbers, since it is a different process, but it is in the whole-Mac CPU. In the 5 minute trial below, it used 0.68% of one core on average at a 10 second interval, while the app used 1.49%.

## Test it

```sh
/usr/bin/python3 scripts/test_measure_resources.py   # the summary math, under a second
scripts/measure-resources.sh --self-test             # also the live sampler, about 30 seconds
```

The math tests read `fixtures/sample-run.csv`, a made-up run whose answers were worked out by hand. CI runs them. The self-test also starts a Python loop that keeps one core busy half the time and writes 1 MB a second into a temporary folder, samples it, and checks the CPU comes out between 25% and 75% and the disk growth near 3,600 MB per hour. The loop quits partway through, which checks that the script stops cleanly and still writes a summary. It also checks Ctrl-C and a short baseline. It never touches Recall or its data folder.

## Results

`trials/` holds a 5 minute trial on the M5 Max, taken to prove the tool works. Recall averaged 1.49% of one core and 17 MB of footprint. The Mac was on battery in its low power mode, busy with coding agents and builds, and a second RecallApp from an integration test was running, so the battery drain (1,080 mAh per hour, about 13.7 W for the whole Mac) mostly measures that other work. These are not README numbers. The real numbers need the one-hour run above, with Screenpipe quit, on each Mac.
