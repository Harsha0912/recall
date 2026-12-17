# Roll back a candidate whose database never opened without waiting out the health limit

The health wait after a switch ends early in one case only. The new build
must keep reporting `error` with no `databaseSchema` and no capture
`sources` through the startup grace and for one more grace period. The
enrolled source must also be a different build. A status like that means
the app has no open database and no capture sources running. After a failed
open, the app keeps that state until someone chooses Retry, so no capture
can follow. Before this change the runner polled until the full health limit
anyway. The original recorder stayed stopped and the candidate recorded
nothing for about 100 more seconds with the production limit of 120 seconds.

The grace is half the health limit, at most 10 seconds. Any probe that does
not show the state restarts the second grace period. A candidate whose
database is open runs its capture sources and lists them in `sources` as
soon as they report after its first capture tick. A failed tick together
with a failed schema read can show the same state only until then, which is
normally far shorter than the second grace period.

Every other state keeps the full wait:

- `error` with an open database, and `needs-permission`, come from the
  latest capture tick. They clear on their own when a later tick succeeds
  or someone grants permission.
- `starting` without a message can be the short gap between the database
  opening and the first capture tick.
- A relaunched original during recovery is the enrolled source, so it never
  gets the early verdict.
- A changed or revoked enrollment keeps the full wait for the current pass.
  The next pass starts from the new enrollment.

The verdict itself is unchanged: no capture means roll back. Only the time
spent waiting for a capture that cannot come is removed. Someone who chooses
Retry after the early verdict can no longer keep the candidate. A Retry
that is still reopening the database shows `starting` and restarts the
second grace period. Only a Retry that has already failed again can be
overtaken by the verdict.

## Measured on synthetic fixtures

The stand-in recorder in `UpdateRunnerTests` was run through the actual
runner, supervisor and process host, with the production poll and interval
and a 40 second health limit. Baseline and change were run alternately for
7 pairs. A candidate whose database never opened rolled back in a median of
26.9 seconds instead of 49.4, and every pair was faster.
Successful switches did not change beyond noise. The harness is not part of
the repository. These are synthetic numbers, not a measurement of the real
app.
