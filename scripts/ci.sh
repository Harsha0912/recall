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
serial_cases=(
  aSlowHandlerIsNotCutOffByTheReadDeadline
  aHandlerThatRunsPastItsBudgetGetsServiceUnavailable
  historyAddressAndAuthSurviveTheRestartThatInstallsAnUpdate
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
  scrubKeepsItsCopyOutOfMemory
  aMicrophoneInUseIsRetriedWithGrowingWaits
  aMissingPermissionIsReportedAndCheckedCalmly
  aDeviceChangeSavesTheChunkAndStartsAgain
  pauseDropsTheChunksWaitingForTranscription
  discardingAlsoDropsChunksWaitingForTheHandler
  anUnsureSpeechCheckKeepsTheAudio
  aChunkIsSavedEncryptedWithARowAndHandedOver
  audioAfterAPauseAndResumeDuringAStartIsKept
  theWatchFiresWhenTheParentExits
  theWatchFiresAtOnceForAParentThatIsAlreadyGone
  speechIsSavedSoonAfterItEndsWithNoScreenMomentToMatch
  aReplayCutMakesNoPlayableAudioBeforeTheWordsAreSaved
  speechOnBothStreamsCarriesOnInTheSameStretchAfterAReplayCut
  aHeadTheSpeechCheckCannotJudgeIsLeftInItsChunk
  aHeadIsJudgedOnWholeWindowsOfTheSpeechCheck
  aReplacedSearchStopsInsideTheDatabaseAndLeavesItUsable
)
for test_name in "${serial_cases[@]}"; do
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

runs_here() {
  local part=others
  if [[ $'\n'"$app_and_audio_names"$'\n' == *$'\n'"$1"$'\n'* ]]; then
    part=app-and-audio
  fi
  [[ "$test_part" == all || "$test_part" == "$part" ]]
}

expect_passed() {
  if runs_here "$1"; then
    grep -F "$2" "$3"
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
  /usr/bin/python3 -IB scripts/test_disk_image.py
  xcrun swiftc -swift-version 6 -j 6 -typecheck scripts/make-install-picture.swift
  /usr/bin/python3 -IB scripts/test_distribute.py
  /usr/bin/python3 -IB scripts/test_collect_licenses.py
  /usr/bin/python3 -IB scripts/test_release_readiness.py
  bash scripts/test-build-identity.sh
  bash scripts/test-build-signing.sh
  bash scripts/test-release-values.sh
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

processes_under() {
  local child
  for child in $(pgrep -P "$1"); do
    echo "$child"
    processes_under "$child"
  done
}

show_a_freeze() {
  set +e
  local script=$1 waited=0 tests pid
  while (( waited < ${FREEZE_AFTER:-360} )); do
    sleep 5 > /dev/null 2>&1
    kill -0 "$script" 2> /dev/null || return
    waited=$(( waited + 5 ))
  done
  for tests in $(processes_under "$script"); do
    [[ "$(ps -ww -o comm= -p "$tests")" == *swiftpm-testing* ]] || continue
    echo "The main tests are still running after $waited seconds. What they are doing:"
    ps -ww -o pid,ppid,etime,state,command -p "$tests" $(processes_under "$tests") | cut -c1-200
    for pid in "$tests" $(processes_under "$tests"); do
      echo "Process $pid"
      sudo -n sample "$pid" 2 -mayDie 2>&1 | head -n 3000
    done
  done
}

main_group() {
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    show_a_freeze "$$" &
    trap "kill $! 2> /dev/null || true" EXIT
  fi
  log="$RUNNER_TEMP/swift-tests.log"
  swift test --skip-build --skip "$probes|$legacy|$app" 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
}

serial_group() {
  app_and_audio_names="$(grep -rhoE '(func|struct|class|actor|enum) +[[:alnum:]_]+' Tests/RecallAppTests Tests/RecallAudioTests | sed 's/.* //')"
  log="$RUNNER_TEMP/process-and-audio-tests.log"
  swift test --skip-build --no-parallel --filter "$probes" 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
  expect_passed updateProcessHealthPreservesHistoryAcrossRollback 'Test updateProcessHealthPreservesHistoryAcrossRollback() passed' "$log"
  expect_passed updateProcessHealthRejectsCallBeforeStop 'Test updateProcessHealthRejectsCallBeforeStop() passed' "$log"
  expect_passed audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock 'Test audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock(pausedDuringTheStart:) with 2 test cases passed' "$log"
  for test_name in "${serial_cases[@]}"; do
    expect_passed "$test_name" "Test $test_name() passed" "$log"
  done
  for suite in "${image_suites[@]}"; do
    expect_passed "$suite" "Suite $suite passed" "$log"
  done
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
