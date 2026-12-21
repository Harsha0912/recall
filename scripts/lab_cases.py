def select(prefix, *names, arguments=None):
    cases = {name + "()": 1 for name in names}
    cases.update(arguments or {})
    return {name: (prefix + name, count) for name, count in cases.items()}


REGISTRATION = select(
    "RecallKitTests.",
    "codexRetargetedManualProfileCannotReuseAnEarlierHandshake",
    arguments={
        "aiSetupVerifiesOnlyCurrentClientAndRegistration(_:)": 2,
        "aiSetupReconnectsAfterRecallMoves(_:age:)": 10,
    },
)

ONBOARDING = {
    "first launch": {
        **select(
            "RecallAppTests.",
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
        ),
        **select(
            "RecallAppTests.InitialCaptureGuardTests/",
            "aMissingPauseOffersRetryWithoutBlamingTheDatabase",
            "aMissingControlFileCannotEstablishTheInitialPause",
            "aPauseMustLastUntilSetupFinishes",
            "aPauseLostWhileTheLibraryOpensStopsStartup",
        ),
    },
    "guidance": {
        **select(
            "RecallAppTests.OnboardingGuidanceTests/",
            "welcomeExplainsSharingAndOffersManualCopyOnlyOnFailure",
            "completionOpensTheGuideWithoutConnectingAClient",
            "returnSearchesAndEscapeDismissesWithoutOpeningSetup",
            "theAgentAttachmentIncludesSetupAndAFreshTest",
            "anInitializedSessionNeedsAResultMatchingLocalSearch",
        ),
        **select(
            "RecallAppTests.FirstSearchCheckTests/",
            "aFreshLibraryOffersALocalExampleWithoutAClient",
            "pauseAndMissingPermissionKeepSavedHistorySearchable",
            "aRecordingTickAloneCannotConfirmScreenText",
            "unavailableHistoryDoesNotOfferASearchOrRetry",
            "missingDatabaseGuidanceProtectsHistoryAcrossAllThreeSurfaces",
            "losingTheDatabaseReplacesRetryAndRejectsStaleActions",
            "startupAndFirstPauseFailuresCanStillRetryOnce",
            "sessionVerificationStillRequiresCheckingAnAnswer",
        ),
    },
    "local search and recovery": select(
        "RecallAppTests.",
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
    "client prompts": select(
        "RecallAppTests.",
        "connectWaitsForConfirmationAndVerification",
        "unsafeOrAbsentClientsNeverOfferChanges",
        "retryAfterAnErrorOnlyChecksStatus",
        "setupFailuresShowOnlyTheAffectedActionAndSafeReason",
    ),
    "client setup": {
        **select(
            "RecallKitTests.",
            "desktopSetupPreservesPreferencesAndEditedServers",
            "codexRetainsUnrelatedTOMLAndRollsBackFailedVerification",
            "detectionDoesNotLaunchTheCodexCLI",
            "codexManualDefaultPreservesToolApprovalsAndNeverClaimsOwnership",
            arguments={
                "aiSetupRequiresInstallation(_:)": 2,
                "aiSetupPreservesPreexistingEntries(_:)": 2,
                "aiSetupNeverOverwritesConflictingCodexProfiles(_:)": 3,
                "desktopSetupRejectsMalformedProfiles(_:)": 5,
            },
        ),
        **select(
            "RecallCLITests.",
            "codexSetupReportsMissingCLIAndFailedAdd",
            "codexSetupPassesLiteralArgumentsOnlyOnce",
            arguments={
                "codexSetupNeverAddsOnConflictOrUnreadableList(_:)": 6,
            },
        ),
    },
    "registration": REGISTRATION,
}

RELIABILITY = {
    "encrypted database and recovery": {
        **select(
            "RecallStorageTests.",
            "anOlderFileIsCopiedStillEncryptedBeforeItIsUpgraded",
            "offlineRestoreSearchesOnlyTheSavedCopy",
            "missingKeyForExistingDatabaseIsAnErrorAndMakesNoNewKey",
            "reopeningWithAWrongKeyFails",
            "aFailedCopyChangesNothingAndLeavesNoHalfBackup",
            "aBackupMadeInTheSameSecondIsNeverDeletedByTheFailedCopy",
            "tooLittleFreeSpaceStopsBeforeCopyingAndSaysHowMuchIsNeeded",
        ),
        **select(
            "RecallStorageTests.BackupRetirementTests/",
            "reopenFinishesOnlyTheCommittedCopiesAndKeepsLaterWrites",
        ),
    },
    "media and simulated storage": {
        **select(
            "RecallKitTests.",
            "backingUpCopiesFinishedRecordingsAndKeepsThemOnThisMac",
            "aFourMonthOldRecordingGoesToDriveStaysSearchableAndComesBack",
            "restoringFailsWhenDriveHasNoCopy",
            "aCopyOnDriveThatDoesNotMatchIsNotTrusted",
            "offloadKeepsMediaWhenTheRecheckedCopyHasAnotherChecksum",
            "offloadKeepsMediaWhenTheSecondListingFails",
            "archivingStopsAtTheFirstUploadWhenDriveIsFull",
            "deletingAnOffloadedRecordingWhileItIsRestoredWins",
        ),
        **select("RecallDriveTests.", "aDownloadThatDoesNotMatchLeavesNothingBehind"),
    },
    "registration": REGISTRATION,
    "interrupted setup and reconnection": {
        **select(
            "RecallKitTests.",
            arguments={
                "aiSetupCancelledMoveKeepsOriginalConnection(_:)": 2,
                "codexFailedMoveRestoresOriginalConnection(interruption:)": 2,
            },
        ),
        **select("RecallServerTests.", "twoServersAddToOneReceiptAndReconnectingKeepsIt"),
    },
}

SWIFT = {
    "onboarding": ONBOARDING,
    "search": {"search and memory": select("RecallAppTests.", "syntheticSearchMemory")},
    "meeting": {"generated meetings": select("RecallAppTests.MeetingLabTests/", "generatedMeetings")},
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

DRIVERS = {
    "search": "syntheticSearchMemory()",
    "meeting": "generatedMeetings()",
    "reliability": "offlineRestoreSearchesOnlyTheSavedCopy()",
}

IDS = {name: test_id for lab in SWIFT.values() for group in lab.values()
       for name, (test_id, _) in group.items()}


def expected(labs):
    return {name: count for lab in labs for group in SWIFT[lab].values()
            for name, (_, count) in group.items()}
