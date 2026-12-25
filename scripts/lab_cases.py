def select(prefix, *names, arguments=None):
    cases = {name + "()": None for name in names}
    cases.update(arguments or {})
    return {name: (prefix + name, inputs) for name, inputs in cases.items()}


def literals(parameter, *values):
    return {f'{parameter} → "{value}"' for value in values}


CLIENTS = {"app → .claudeDesktop", "app → .codex"}
LISTING = """cat <<'END'
[{"name":"recall","enabled":true,"transport":{
    "type":"stdio","command":"/Apps/Recall Test/recall",
    "args":["mcp","--data-dir","/Volumes/It's a test/$data"]
}}]
END"""


REGISTRATION = select(
    "RecallKitTests.",
    "codexRetargetedManualProfileCannotReuseAnEarlierHandshake",
    arguments={
        "aiSetupVerifiesOnlyCurrentClientAndRegistration(_:)": CLIENTS,
        "aiSetupReconnectsAfterRecallMoves(_:age:)": {
            f"{app}, age → {age}" for app in CLIENTS for age in (1, 60, 299, 300, 301)
        },
    },
)

ONBOARDING = {
    "first launch": {
        **select(
            "RecallAppTests.",
            "thereIsOneStepPerPermissionInOrder",
            "theListsAreExplainedWithoutDraggingAndOnlyScreenRecordingMayReopen",
            "theWindowOpensOnFirstLaunchEvenWithEverythingGranted",
            "theWindowStaysAwayForSkippedPermissions",
            "theWindowComesBackWhenAPermissionGoesMissing",
            "theRecordRoundTripsAndIsPrivate",
            "allowingAccessShowsTheDragHelperAndOnlyTheMicrophoneIsAsked",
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
                "aiSetupRequiresInstallation(_:)": CLIENTS,
                "aiSetupPreservesPreexistingEntries(_:)": CLIENTS,
                "aiSetupNeverOverwritesConflictingCodexProfiles(_:)": literals(
                    "listing", "invalid",
                    '[{"name":"recall","enabled":false,"transport":{"type":"stdio"}}]',
                    '[{"name":"recall","enabled":true,"transport":{"type":"streamable_http"}}]',
                ),
                "desktopSetupRejectsMalformedProfiles(_:)": literals(
                    "raw", "bad", "[]", '{"mcpServers":[]}', '{"mcpServers":{},"mcpServers":{}}',
                    '{"a":1,}',
                ),
            },
        ),
        **select(
            "RecallCLITests.",
            "codexSetupReportsMissingCLIAndFailedAdd",
            "codexSetupPassesLiteralArgumentsOnlyOnce",
            arguments={
                "codexSetupNeverAddsOnConflictOrUnreadableList(_:)": literals(
                    "script", "exit 1", "echo malformed",
                    LISTING.replace("true", "false"), LISTING.replace("$data", "other"),
                    """echo '[{"name":"recall","enabled":true,"transport":{"type":"streamable_http"}}]'""",
                    """echo '[{"name":"recall","enabled":true,"transport":{"type":"stdio","command":"/other","args":[]}}]'""",
                ),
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
                "aiSetupCancelledMoveKeepsOriginalConnection(_:)": CLIENTS,
                "codexFailedMoveRestoresOriginalConnection(interruption:)": literals(
                    "interruption", "reject-moved", "restore-moved",
                ),
            },
        ),
        **select("RecallServerTests.", "twoServersAddToOneReceiptAndReconnectingKeepsIt"),
    },
}

REPLAY = {
    "open a found moment": {
        **select(
            "RecallAppTests.SearchDragTests/",
            "aRangeDraggedBackwardsDeepInHistoryOpensOnlyThatRangeAndBackRestoresIt",
        ),
        **select(
            "RecallAppTests.",
            "openingTimelineStartsAtOneRequestedFrameBeforeOrDuringTheRead",
            "openingTimelineRequiresOneFreshUnmodifiedForwardPress",
            "openingTimelineAcceptsANewTapAfterExpiryWithoutRenewingOldInput",
            "openingTimelineDropsInputOnCancellationDenialAndReadFailure",
        ),
    },
    "pointer and keys": select(
        "RecallAppTests.",
        "timelineZoomKeepsTheDefaultScrubAndExactEdges",
        "timelineZoomDragPastAnEdgeAutoscrollsToTheExactEnd",
        "timelineZoomButtonsTakeEdgeClicksAndLeaveRoomToCancel",
        "timelineKeysScrubJumpBetweenMomentsAndToggle",
        "timelineLayoutMapsThePointerOnlyOntoSelectedTime",
    ),
    "stale or missing media": select(
        "RecallAppTests.",
        "timelineRejectsARecordChangedAfterItWasOpened",
        "timelineChecksTheRecordAgainBeforeEveryReplay",
        "timelineStopsOnTeardownAndWhenAccessIsWithdrawn",
        "timelineReportsMissingFramesAndAudioWithoutLosingTheTranscript",
        "timelineNeverPlaysAcrossAnUnselectedGap",
    ),
    "back to search": select(
        "RecallAppTests.SearchDragTests/",
        "oneClickOnTheChevronOrItsPaddingReturnsToTheMarkedSearch",
        arguments={
            "anExpandedTimelineReturnsToTheSearchSizeAndScrollOnEscapeOrBack(atEnd:)": {
                "atEnd → false", "atEnd → true",
            },
        },
    ),
}

SWIFT = {
    "onboarding": ONBOARDING,
    "search": {"search and memory": select("RecallAppTests.", "syntheticSearchMemory")},
    "meeting": {"generated meetings": select("RecallAppTests.MeetingLabTests/", "generatedMeetings")},
    "reliability": RELIABILITY,
    "replay": REPLAY,
}
CI_LABS = ("onboarding", "search", "meeting", "reliability")

MEETINGS = {
    "pair": (17, 24000, 6),
    "mixed": (31, 36000, 12),
    "room": (31, 36000, 12),
    "long": (47, 660000, 220),
    "held": (73, 30000, 8),
}
MEETING_TEST = "RecallAppTests.MeetingLabTests.generatedMeetings()"
SEARCH_TOTALS = {"panel": 30, "mcp": 30, "mic": 2}
SEARCH_SINGLE_HITS = {"panel": 18, "mcp": 16, "mic": 1}
SEARCH_EMPTY = {"panel": 8, "mcp": 10, "mic": 1}
SEARCH_CONTROLS = {
    "test_both_splits", "test_opposite_intent_and_late_or_protected_evidence",
    "test_repeats_and_false_provenance", "test_missing_or_malformed_evidence", "test_cli_status",
}

DRIVERS = {
    "search": "syntheticSearchMemory()",
    "meeting": "generatedMeetings()",
    "reliability": "offlineRestoreSearchesOnlyTheSavedCopy()",
}

TESTS = {name: value for lab in SWIFT.values() for group in lab.values() for name, value in group.items()}
IDS = {name: test_id for name, (test_id, _) in TESTS.items()}
INPUTS = {name: inputs for name, (_, inputs) in TESTS.items() if inputs is not None}


def expected(labs):
    return {name: len(inputs) if inputs is not None else 1 for lab in labs for group in SWIFT[lab].values()
            for name, (_, inputs) in group.items()}
