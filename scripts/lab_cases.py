def single(*names):
    return {name + "()": 1 for name in names}


REGISTRATION = {
    "aiSetupVerifiesOnlyCurrentClientAndRegistration(_:)": 2,
    "aiSetupReconnectsAfterRecallMoves(_:age:)": 10,
    "codexRetargetedManualProfileCannotReuseAnEarlierHandshake()": 1,
}

ONBOARDING = {
    "first launch": single(
        "thereIsOneStepPerPermissionInOrder",
        "onlyScreenRecordingWarnsAboutQuitAndReopen",
        "theWindowOpensOnFirstLaunchEvenWithEverythingGranted",
        "theWindowStaysAwayForSkippedPermissions",
        "theWindowComesBackWhenAPermissionGoesMissing",
        "theRecordRoundTripsAndIsPrivate",
        "allowingADeniedPermissionOpensItsSettingsPage",
        "theStepsTurnGreenOnRefresh",
        "verificationNoMicSkipsRequestsSettingsAndOnboarding",
        "theFirstLaunchPauseShowsResumeInTheMenu",
        "theFirstLaunchPauseDropsAnOldTimedResume",
        "aLaterLaunchAfterOnboardingDoesNotPause",
        "aMissingPauseOffersRetryWithoutBlamingTheDatabase",
        "aMissingControlFileCannotEstablishTheInitialPause",
        "aPauseMustLastUntilSetupFinishes",
        "aPauseLostWhileTheLibraryOpensStopsStartup",
    ),
    "guidance": single(
        "welcomeExplainsSharingAndOffersManualCopyOnlyOnFailure",
        "completionOpensTheGuideWithoutConnectingAClient",
        "returnSearchesAndEscapeDismissesWithoutOpeningSetup",
        "theAgentAttachmentIncludesSetupAndAFreshTest",
        "anInitializedSessionNeedsAResultMatchingLocalSearch",
        "aFreshLibraryOffersALocalExampleWithoutAClient",
        "pauseAndMissingPermissionKeepSavedHistorySearchable",
        "aRecordingTickAloneCannotConfirmScreenText",
        "unavailableHistoryDoesNotOfferASearchOrRetry",
        "missingDatabaseGuidanceProtectsHistoryAcrossAllThreeSurfaces",
        "losingTheDatabaseReplacesRetryAndRejectsStaleActions",
        "startupAndFirstPauseFailuresCanStillRetryOnce",
        "sessionVerificationStillRequiresCheckingAnAnswer",
    ),
    "local search and recovery": single(
        "panelKeywordSearchUsesLocalServiceAndSafeAvailabilityMessage",
        "panelStaysSearchableWhilePausedAndClearsOnDatabaseClose",
        "panelDoesNotRestorePendingSearchAfterLockOrSleep",
        "setupActionsOpenFromTheirSettingsSections",
        "theMenuOpensNativeSearch",
        "searchIsAvailableDuringStartupUnlessLockedOrAsleep",
        "whenTheDatabaseFailsToOpenTheSearchItemIsOff",
        "whilePausedTheMenuOffersResumeOnly",
        "aSearchShortcutConflictLeavesTheMenuAvailableWithRecoveryAdvice",
        "deleteWaitsForTheDatabaseAndAFailureOffersRetry",
    ),
    "client prompts": single(
        "connectWaitsForConfirmationAndVerification",
        "unsafeOrAbsentClientsNeverOfferChanges",
        "retryAfterAnErrorOnlyChecksStatus",
        "setupFailuresShowOnlyTheAffectedActionAndSafeReason",
    ),
    "client setup": {
        **single(
            "desktopSetupPreservesPreferencesAndEditedServers",
            "codexSetupReportsMissingCLIAndFailedAdd",
            "codexSetupPassesLiteralArgumentsOnlyOnce",
            "codexRetainsUnrelatedTOMLAndRollsBackFailedVerification",
            "detectionDoesNotLaunchTheCodexCLI",
            "codexManualDefaultPreservesToolApprovalsAndNeverClaimsOwnership",
        ),
        "aiSetupRequiresInstallation(_:)": 2,
        "aiSetupPreservesPreexistingEntries(_:)": 2,
        "aiSetupNeverOverwritesConflictingCodexProfiles(_:)": 3,
        "desktopSetupRejectsMalformedProfiles(_:)": 5,
        "codexSetupNeverAddsOnConflictOrUnreadableList(_:)": 6,
    },
    "registration": REGISTRATION,
}

RELIABILITY = {
    "encrypted database and recovery": single(
        "anOlderFileIsCopiedStillEncryptedBeforeItIsUpgraded",
        "offlineRestoreSearchesOnlyTheSavedCopy",
        "missingKeyForExistingDatabaseIsAnErrorAndMakesNoNewKey",
        "reopeningWithAWrongKeyFails",
        "aFailedCopyChangesNothingAndLeavesNoHalfBackup",
        "aBackupMadeInTheSameSecondIsNeverDeletedByTheFailedCopy",
        "tooLittleFreeSpaceStopsBeforeCopyingAndSaysHowMuchIsNeeded",
        "reopenFinishesOnlyTheCommittedCopiesAndKeepsLaterWrites",
    ),
    "media and simulated storage": single(
        "backingUpCopiesFinishedRecordingsAndKeepsThemOnThisMac",
        "aFourMonthOldRecordingGoesToDriveStaysSearchableAndComesBack",
        "restoringFailsWhenDriveHasNoCopy",
        "aCopyOnDriveThatDoesNotMatchIsNotTrusted",
        "aDownloadThatDoesNotMatchLeavesNothingBehind",
        "offloadKeepsMediaWhenTheRecheckedCopyHasAnotherChecksum",
        "offloadKeepsMediaWhenTheSecondListingFails",
        "archivingStopsAtTheFirstUploadWhenDriveIsFull",
        "deletingAnOffloadedRecordingWhileItIsRestoredWins",
    ),
    "registration": REGISTRATION,
    "interrupted setup and reconnection": {
        "aiSetupCancelledMoveKeepsOriginalConnection(_:)": 2,
        "codexFailedMoveRestoresOriginalConnection(interruption:)": 2,
        "twoServersAddToOneReceiptAndReconnectingKeepsIt()": 1,
    },
}

SWIFT = {
    "onboarding": ONBOARDING,
    "search": {"search and memory": single("syntheticSearchMemory")},
    "meeting": {"generated meetings": single("generatedMeetings")},
    "reliability": RELIABILITY,
}

MEETINGS = {
    "pair": (17, 24000, 6),
    "mixed": (31, 36000, 12),
    "room": (31, 36000, 12),
    "long": (47, 660000, 220),
    "held": (73, 30000, 8),
}
MEETING_TEST = "RecallAppTests.MeetingLabTests.generatedMeetings()"
SEARCH_TOTALS = {"panel": 30, "mcp": 30, "mic": 2}
SEARCH_CONTROLS = {
    "test_both_splits", "test_opposite_intent_and_late_or_protected_evidence",
    "test_repeats_and_false_provenance", "test_missing_or_malformed_evidence", "test_cli_status",
}


def expected(labs):
    return {name: count for lab in labs for group in SWIFT[lab].values()
            for name, count in group.items()}
