# Assess a signed release review before acting

[UpdateAssessment](../../Sources/RecallKit/UpdateAssessment.swift) inspects
two local bundles. It returns their identities, a decision and an optional
next check time. Inspection errors stop the assessment. It schedules nothing,
writes no history and never launches or replaces a bundle.

An independent reviewer signs `Review.signingBytes()` with Ed25519. The
versioned message includes both complete build identities, the channel,
both release sequences and the validity window in Unix seconds. The issue
time is inclusive and expiry is exclusive. The caller must pin the public
key and channel independently of the review. Two releases may display the
same version.

The caller must supply trusted time, the last observed time, the installed
sequence and the highest sequence already accepted on that channel.
Before acting, serialize access, reassess with fresh safety and schema
observations and durably reserve the candidate sequence. Preserve that
high-water mark across rollback. Without independent history, the same
review could pass twice. Key distribution, review issuance, durable history
and the scheduler remain outside this offline assessment.

Both triggers respect the first 24 hours of an active benchmark. A deferred
check reports the later applicable deadline. A completed daily assessment
suggests another check in 24 hours. Manual checks leave the daily schedule
alone. Uncertain observations require fresh evidence.
