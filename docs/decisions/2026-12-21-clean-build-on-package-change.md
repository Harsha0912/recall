# A changed package file starts CI from a clean build

December 21, 2026

CI restores a saved `.build` folder. When `Package.swift` stopped listing the search page, the old copy stayed in that folder and the 12 page tests still passed. With a clean build, the tests that read the page failed.

The saved folder's name now depends on `Package.swift` as well as `Package.resolved`. A change to either starts from a clean build, until `main` has saved a new folder. That check takes longer. The package file rarely changes.
