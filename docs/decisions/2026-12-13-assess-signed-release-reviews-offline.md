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

[UpdateJournal](../../Sources/RecallKit/UpdateJournal.swift) takes the pinned
assessment for signed reservations. On a trusted first use, bootstrap an empty
journal with the installed sequence, highest accepted sequence, last observed
time and original launch ID. Later reservations require the latest completed
checkpoint ID. Unsigned fixture journals cannot migrate in place.

Under one lock, `reserve` inspects both bundles again and checks the signed
review against current observations. One encrypted checkpoint records the
stop request and raises the highest accepted sequence. Its authentication
binds the key and channel. Only verified success advances the installed
sequence. Rollback keeps the previous installed sequence and consumes the
failed review.

The checkpoint retains the signed validity window. Reconciliation at or
after expiry cannot authorize an exchange, candidate launch or successful
candidate verification. With verified identities and safe rollback, relaunch
the original if still installed, restore it after exchange, or stop a running
candidate first. Recovery still requires fresh health evidence for the original.
Ambiguous observations require attention. A saved step is never standing
permission to act. A future installer must recheck time and safety immediately
before performing any forward action.

The caller must supply trusted time, launch, benchmark, pause and safety
observations. Never bootstrap automatically after loss. An external actor
could replay a whole older valid file unless an independent trusted record
detects it. This offline path provides no such record, key distribution,
review issuance, scheduler or installer.

Both triggers respect the first 24 hours of an active benchmark. A deferred
check reports the later applicable deadline. A completed daily assessment
suggests another check in 24 hours. Manual checks leave the daily schedule
alone. Uncertain observations require fresh evidence.
