# Verify each lab against a fixed list of cases

The [offline command](../../scripts/labs.py) selects each module, suite and function from [the case list](../../scripts/lab_cases.py). A suite filter can start a new test that checks a real permission. A renamed test can disappear while the remaining tests still pass. Even the right total can hide a change to the 300-second reconnection boundary. We check the completed signatures and the full set of inputs behind each total. Shared registration cases run once.

The [evidence checks](../../scripts/lab_evidence.py) keep a Swift test result separate from the answers it produced. The search and meeting labs reuse their own graders. A successful search test can still return the wrong decision. The [restore test](../../Tests/RecallStorageTests/OfflineReliabilityTests.swift) makes the original and the backup disagree, so searching the original cannot pass by accident.

This costs a case list to review when a test changes. A new Swift output format can leave a run inconclusive until the [controls](../../scripts/test_labs.py) cover it. The [guide](../offline-labs.md) explains which evidence each lab needs.
