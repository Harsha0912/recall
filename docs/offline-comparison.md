# Compare two offline candidates

Choose the approved baseline and freeze the candidate before either held run. Use the same machine, load, build configuration and RECAL-153 full suite. Pass the two original JSON reports in that order. The comparator reads no answer key, prompts, source history or models.

```sh
python3 -IB scripts/compare_offline.py baseline.json candidate.json
python3 -IB scripts/test_compare_offline.py
```

## Rules fixed before comparison

- Exit 0 means the synthetic comparison passed. Exit 1 means hold. Exit 2 means inconclusive. Only complete, clean full reports can pass. Fast or interrupted runs, changed fixture hashes including the answer key, mismatched question sets, missing required measurements and unsupported model configurations cannot pass. The caller chooses the approved baseline. Report files are unsigned and must come from trusted runs.
- Compare the panel and MCP separately on base and held. Require at least 90% first and 95% within five in each, every negative empty and zero unsafe, stale or duplicate hits. Recompute from ranks. Hold even within tolerance if any previous first or top-five answer loses that position category. Show other movements without blocking. A pre-existing threshold miss still holds. Never offset a regression with an improvement elsewhere.
- Require the existing workday, privacy, PCM replay, negative controls and MCP cost checks to pass. No tolerance for a lost workday observation, excluded sample, wrong route, missing evidence or broken call. Keep the existing history schema advisory. Token estimates cover separate synthetic sessions.
- Hold a workday resource increase only if it exceeds both 25% and an absolute floor of 100 ms CPU, 250 ms elapsed or 64 MiB test-process peak RSS. Hold first retained audio more than 200 ms later on any positive case or over 1,000 ms. Flag median first-hit latency increases above both 25% and 25 ms only for identical correct-first question sets. Never compare build time as application speed. These are provisional noise tolerances for synthetic checks. Repeat under comparable conditions to investigate a hold.
- No result clears a release by itself. Live capture, sustained resource use, real recovery, actual media deletion, installed model quality, computer use and fresh-agent answers need separate evidence. RECAL-72 owns the latter two. Reported causes identify observed failing checks, not a diagnosis.

Both reports must agree with their own measurements. Missing delays, invalid injected controls, impossible token distributions and contradictory success or failure labels make the comparison inconclusive. Input and output peaks can occur on different calls. Each reported total quantile must fit the bounds obtained by adding the other component’s minimum and maximum to the corresponding component quantile.

The `checks` object distinguishes existing, resolved and newly failing checks by split and client, audio scenario and route, or measurement. A category can appear under both resolved and regressed when failures move. For example, fixing an unsafe panel hit cannot excuse a new unsafe MCP hit.
