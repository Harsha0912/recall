# Capture holds writes when the disk is nearly full

When free space drops under 5 GB, ReCall stops saving screen video and keeps accessibility screen text and audio. Under 1 GB it stops screen and audio capture. Video comes back at 6 GB and capture at 2 GB. The extra gigabyte keeps the state from flapping when free space hovers near a line.

Why: before this, nothing in capture read free space. Video kept encoding when writes failed, and the fitted retention budget runs only every 6 hours and always keeps the last 24 hours. On anjali's Mac, macOS warnings started near 5 GB free, which is under the 10 GB warning in Settings > Storage. 1 GB leaves room for the SQLite WAL and checkpoints. ReCall grows by about 300 MB a day, so it is rarely what fills the disk. The aim is to stop adding writes while macOS is short of space.

How: `DiskSpace` in `Sources/RecallKit/DiskSpace.swift` holds the thresholds. Housekeeping reads `DatabaseUpgrade.availableBytes` at most once a minute. `AwayGate.adjusted` applies the hold to every capture source, so the user's saved switches never change. There is no setting.

The input callbacks and each screen text tick also check the latest in-memory disk level. That closes the gap while the source update waits in the queue. Already accepted data can finish saving. The disk hold leaves Settings and Search accessible and does not add any disk reads.

Cost: OCR fallback pauses with video, and the indexer keeps running below 1 GB. Tests: `Tests/RecallKitTests/DiskSpaceTests.swift`, the disk tests in `LifecycleCoordinatorTests.swift`, and `lowDiskShowsALineThatOpensStorage` in `MenuModelTests.swift`. See RECAL-85.
