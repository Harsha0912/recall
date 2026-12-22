#!/bin/bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [[ -z "${RUNNER_TEMP:-}" ]]; then
  RUNNER_TEMP="$(mktemp -d)"
fi

probes='updateProcessHealth|^RecallAudioTests\.'
image_suites=(
  MCPVisualTests
  MCPVisualCheckTests
  MCPVisualCoverageTests
  MCPVisualEvidenceTests
  MCPVisualGateTests
  MCPVisualIntervalTests
  MCPVisualRegionCoverageTests
  MCPVisualRegionTests
  MCPVisualReviewExpiryTests
  VisualEndpointsTests
  MCPFullImageAccessTests
  MarkedScreenImageTests
)
for suite in "${image_suites[@]}"; do
  probes="$probes|^RecallServerTests\.$suite/"
done
app_and_audio_cases=(
  timelineZoomKeepsTheDefaultScrubAndExactEdges
  timelineZoomKeysAnchorThePlayheadAndRefineTheScrub
  timelineZoomScrollPansOnlyWhenZoomedAndCommandScrollZooms
  timelineZoomKeepsThePanWhenAClickAndScrollsArriveTogether
  timelineZoomDragPastAnEdgeAutoscrollsToTheExactEnd
  timelineZoomEdgeDragDuringPlaybackScrollsWithoutJumping
  timelineZoomFollowsJumpsAndKeepsTheRangeAcrossResize
  timelineZoomReachesSecondsOnLongDaysAndStopsOnShortMoments
  pausingKeepsTranscribedAudioReusingADeletedDeferredID
  tenMinutesOfAQuietRoomWriteNothingAndNeverAskTheSpeechCheck
  aMicrophoneInUseIsRetriedWithGrowingWaits
  aMissingPermissionIsReportedAndCheckedCalmly
  aDeviceChangeSavesTheChunkAndStartsAgain
  pauseDropsTheChunksWaitingForTranscription
  discardingAlsoDropsChunksWaitingForTheHandler
  anUnsureSpeechCheckKeepsTheAudio
  aChunkIsSavedEncryptedWithARowAndHandedOver
  audioAfterAPauseAndResumeDuringAStartIsKept
  speechIsSavedSoonAfterItEndsWithNoScreenMomentToMatch
  aReplayCutMakesNoPlayableAudioBeforeTheWordsAreSaved
  speechOnBothStreamsCarriesOnInTheSameStretchAfterAReplayCut
  aHeadTheSpeechCheckCannotJudgeIsLeftInItsChunk
  aHeadIsJudgedOnWholeWindowsOfTheSpeechCheck
)
other_cases=(
  aSlowHandlerIsNotCutOffByTheReadDeadline
  aHandlerThatRunsPastItsBudgetGetsServiceUnavailable
  historyAddressAndAuthSurviveTheRestartThatInstallsAnUpdate
  theWatchFiresWhenTheParentExits
  theWatchFiresAtOnceForAParentThatIsAlreadyGone
)
for test_name in "${app_and_audio_cases[@]}" "${other_cases[@]}"; do
  probes="$probes|$test_name"
done
legacy='LegacyFrameTests|exactFrameRejectsInconsistentClocks|exactFrameMarkersSurviveFractionalMillisecondOffsets'
app='^RecallAppTests\.'

test_part="${RECALL_TEST_PART:-all}"
case "$test_part" in
  all | app-and-audio | others) ;;
  *)
    echo "ci.sh: unknown RECALL_TEST_PART: $test_part" >&2
    exit 64
    ;;
esac

require_part() {
  if [[ "${GITHUB_ACTIONS:-}" == true && -z "${RECALL_TEST_PART:-}" ]]; then
    echo "ci.sh: set RECALL_TEST_PART to app-and-audio, others or all" >&2
    exit 64
  fi
}

print_groups() {
  printf "probes='%s'\nlegacy='%s'\napp='%s'\n" "$probes" "$legacy" "$app"
}

quick() {
  swift format lint --strict --recursive Sources Tests Package.swift
  scripts/check-no-comments.sh
  scripts/check-no-comments.sh --self-test
  /usr/bin/python3 -IB scripts/test_ci_tested.py
  /usr/bin/python3 -IB scripts/test_ci_groups.py
  /usr/bin/python3 -IB scripts/test_ci_times.py
  /usr/bin/python3 -IB scripts/test_verify_screen_images.py
  swift format lint --strict scripts/visual_loop/Pattern.swift scripts/visual_loop/Cleanup.swift
  xcrun swiftc -swift-version 6 -j 6 -parse-as-library scripts/visual_loop/Pattern.swift -o "$RUNNER_TEMP/pattern"
  "$RUNNER_TEMP/pattern" check
  xcrun swiftc -swift-version 6 -j 6 -typecheck scripts/visual_loop/Cleanup.swift
  /usr/bin/python3 scripts/test_measure_resources.py
  /usr/bin/python3 -IB scripts/test_distribute.py
  /usr/bin/python3 -IB scripts/test_release_readiness.py
  bash scripts/test-build-identity.sh
  bash scripts/test-build-signing.sh
  node --test scripts/appcast.test.mjs
  node --test scripts/search-page-*.test.mjs
}

build() {
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    /usr/bin/python3 -IB scripts/ci_times.py restore
  fi
  swift build --build-tests -Xswiftc -enable-incremental-file-hashing \
    --disable-index-store -debug-info-format none
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    /usr/bin/python3 -IB scripts/ci_times.py save
  fi
}

main_group() {
  log="$RUNNER_TEMP/swift-tests.log"
  swift test --skip-build --skip "$probes|$legacy|$app" 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
}

serial_group() {
  log="$RUNNER_TEMP/process-and-audio-tests.log"
  swift test --skip-build --no-parallel --filter "$probes" 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
  if [[ "$test_part" != others ]]; then
    grep -F 'Test audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock(pausedDuringTheStart:) with 2 test cases passed' "$log"
    for test_name in "${app_and_audio_cases[@]}"; do
      grep -F "Test $test_name() passed" "$log"
    done
  fi
  if [[ "$test_part" != app-and-audio ]]; then
    grep -F 'Test updateProcessHealthPreservesHistoryAcrossRollback() passed' "$log"
    grep -F 'Test updateProcessHealthRejectsCallBeforeStop() passed' "$log"
    for test_name in "${other_cases[@]}"; do
      grep -F "Test $test_name() passed" "$log"
    done
    for suite in "${image_suites[@]}"; do
      grep -F "Suite $suite passed" "$log"
    done
  fi
}

legacy_group() {
  log="$RUNNER_TEMP/legacy-frame-tests.log"
  swift test --skip-build --no-parallel --filter "$legacy" 2>&1 | tee "$log"
  grep -F 'Test exactFrameRejectsInconsistentClocks() passed' "$log"
  grep -F 'Test exactFrameMarkersSurviveFractionalMillisecondOffsets() passed' "$log"
  grep -F 'Test exactImageUsesVerifiedSampleTime(scale:) with 2 test cases passed' "$log"
  grep -F 'Test legacyFrameRejectsAnAdjacentSampleEvenWithoutItsRow() passed' "$log"
  grep -F 'Test originalWriterRecoversEachFractionalFrameByOrdinal() passed' "$log"
  grep -F 'Suite LegacyFrameTests passed' "$log"
}

app_group() {
  log="$RUNNER_TEMP/app-tests.log"
  swift test --skip-build --no-parallel --filter "$app" --skip "$probes" 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
}

mcp() {
  /usr/bin/python3 scripts/test_mcp_stdio.py "$(swift build --show-bin-path)/recall"
}

run_part() {
  case "$1" in
    build | main | serial | legacy | app | tests) require_part ;;
  esac
  case "$1" in
    groups) print_groups ;;
    quick) quick ;;
    build) build ;;
    main) main_group ;;
    serial) serial_group ;;
    legacy) legacy_group ;;
    app) app_group ;;
    mcp) mcp ;;
    tests)
      build
      main_group
      serial_group
      legacy_group
      app_group
      ;;
    *)
      echo "ci.sh: unknown part: $1" >&2
      exit 64
      ;;
  esac
}

if (( $# == 0 )); then
  echo "usage: scripts/ci.sh groups|quick|build|main|serial|legacy|app|mcp|tests ..." >&2
  exit 64
fi
for part in "$@"; do
  run_part "$part"
done
