# Verify each lab against a fixed list of cases

The [offline command](../../scripts/labs.py) selects individual test signatures from [the case list](../../scripts/lab_cases.py). A suite filter can start a new test that checks a real permission. A renamed test can disappear while the remaining tests still pass. We check the completed signatures and argument counts and run shared registration cases once.

The [evidence checks](../../scripts/lab_evidence.py) keep a Swift test result separate from the answers it produced. The search and meeting labs reuse their own graders. A successful search test can still return the wrong decision. The [restore test](../../Tests/RecallStorageTests/OfflineReliabilityTests.swift) makes the original and the backup disagree, so searching the original cannot pass by accident.

This costs a case list to review when a test changes. A new Swift output format can leave a run inconclusive until the [controls](../../scripts/test_labs.py) cover it. The [guide](../offline-labs.md) explains which evidence each lab needs.
