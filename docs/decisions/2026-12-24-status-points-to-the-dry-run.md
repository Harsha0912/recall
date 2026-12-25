# Status points to the dry run instead of describing the next cleanup

December 24, 2026

When Recall is over its storage limit, `recall status` used to say what the next cleanup deletes for space, for example "the oldest video" or "nothing". It didn't count what the time limits delete first, so the sentence could be wrong.

Now the "Over budget" line gives the two sizes and points to `recall retention run --dry-run`, which goes through both steps. The price: one more command to see what can go. The summary of the app's last cleanup, with what to change when it couldn't free enough, is still in the "Retention" line of `recall status` while the app runs.

Code: `BudgetPlan.statusLine` in `StorageBudget.swift`. Test: `whenOnlyTextCanMeetTheBudgetNoVideoOrAudioIsDeleted` in `StorageBudgetTests.swift`.
