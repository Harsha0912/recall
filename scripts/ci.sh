#!/bin/bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [[ -z "${RUNNER_TEMP:-}" ]]; then
  RUNNER_TEMP="$(mktemp -d)"
fi

probes='updateProcessHealth|turningOffWaitsForADeletionThatIsStillRunning|^RecallAudioTests\.'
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
  healthAnswersWhileQuestionsKeepEveryCoreBusy
  questionsAreAnsweredWhileEverySharedThreadIsBusy
  anOpenDialogDoesNotHoldBackTheAnswer
  aSaveStuckBehindTheDatabaseIsNoticedByTheRealTimer
)
for test_name in "${serial_cases[@]}"; do
  probes="$probes|$test_name"
done
legacy='LegacyFrameTests|exactFrameRejectsInconsistentClocks|exactFrameMarkersSurviveFractionalMillisecondOffsets'
app='^RecallAppTests\.'
sound='^RecallAudioTests\.'
zoom=''
for test_name in "${serial_cases[@]}"; do
  if [[ "$test_name" == timelineZoom* ]]; then
    zoom="$zoom${zoom:+|}$test_name"
  fi
done
zoom="$app($zoom)\\("
run=''
only=''
never=''
sounds=''
sounds_began=0

division() {
  local each=$1 others="$probes|$legacy"
  "$each" a main main '' "$others|$app"
  "$each" b app-1 app "${app}[MSVu]" "$others"
  "$each" b zoom serial "$zoom" ''
  "$each" c app-2 app "${app}[^MSVu]" "$others"
  "$each" c older legacy "$legacy" ''
  "$each" d sound-1 serial "${sound}[P]" ''
  "$each" d sound-2 serial "${sound}[Mno]" ''
  "$each" d sound-3 serial "${sound}[Ss]" ''
  "$each" d sound-4 serial "${sound}(C|a[A-M])" ''
  "$each" d sound-5 serial "${sound}a[^A-M]" ''
  "$each" d sound-6 serial "${sound}[^CMPSanos]" ''
  "$each" d other serial "$probes" "$sound|$zoom"
}

print_run() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$@"
}

print_groups() {
  printf "probes='%s'\nlegacy='%s'\napp='%s'\n" "$probes" "$legacy" "$app"
}

quick() {
  swift format lint --strict --recursive Sources Tests Package.swift
  scripts/check-no-comments.sh
  scripts/check-no-comments.sh --self-test
  /usr/bin/python3 -IB scripts/test_ci_tested.py
  /usr/bin/python3 -IB scripts/test_ci_parts.py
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

show_what_runs() {
  local script=$1 kind=$2 waited=$3 tests pid
  for tests in $(processes_under "$script"); do
    [[ "$(ps -ww -o comm= -p "$tests")" == *swiftpm-testing* ]] || continue
    echo "The $kind tests are still running after $waited seconds. What they are doing:"
    ps -ww -o pid,ppid,etime,state,command -p "$tests" $(processes_under "$tests") | cut -c1-200
    for pid in "$tests" $(processes_under "$tests"); do
      echo "Process $pid"
      sudo -n sample "$pid" 2 -mayDie 2>&1 | head -n 3000
    done
  done
}

show_a_freeze() {
  set +e
  local script=$1 waited=0
  while (( waited < ${FREEZE_AFTER:-360} )); do
    sleep 5 > /dev/null 2>&1
    kill -0 "$script" 2> /dev/null || return
    waited=$(( waited + 5 ))
  done
  show_what_runs "$script" main "$waited"
}

swift_test() {
  if [[ -n "$run" ]]; then
    set -- --xunit-output "$RUNNER_TEMP/$run.xml" "$@"
  fi
  swift test --skip-build "$@"
}

main_group() {
  local -x SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    show_a_freeze "$$" &
    trap "kill $! 2> /dev/null || true" EXIT
  fi
  log="$RUNNER_TEMP/${run:-swift-tests}.log"
  swift_test ${only:+--filter "$only"} --skip "${never:-$probes|$legacy|$app}" 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
}

serial_lines() {
  echo 'Test updateProcessHealthPreservesHistoryAcrossRollback() passed'
  echo 'Test updateProcessHealthRejectsCallBeforeStop() passed'
  echo 'Test audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock(pausedDuringTheStart:) with 2 test cases passed'
  echo 'Test turningOffWaitsForADeletionThatIsStillRunning(undone:) with 2 test cases passed'
  printf 'Test %s() passed\n' "${serial_cases[@]}"
  printf 'Suite %s passed\n' "${image_suites[@]}"
}

legacy_lines() {
  echo 'Test exactFrameRejectsInconsistentClocks() passed'
  echo 'Test exactFrameMarkersSurviveFractionalMillisecondOffsets() passed'
  echo 'Test exactImageUsesVerifiedSampleTime(scale:) with 2 test cases passed'
  echo 'Test legacyFrameRejectsAnAdjacentSampleEvenWithoutItsRow() passed'
  echo 'Test originalWriterRecoversEachFractionalFrameByOrdinal() passed'
  echo 'Suite LegacyFrameTests passed'
}

need_lines() {
  local line
  while IFS= read -r line; do
    grep -F "$line" "$log"
  done
}

serial_group() {
  log="$RUNNER_TEMP/process-and-audio-tests.log"
  swift test --skip-build --no-parallel --filter "$probes" 2>&1 | tee "$log"
  serial_lines | need_lines
}

one_at_a_time() {
  log="$RUNNER_TEMP/$run.log"
  if [[ "$run" == sound-* ]]; then
    set -- --ignore-lock
  fi
  swift_test "$@" --no-parallel --filter "$only" ${never:+--skip "$never"} 2>&1 | tee "$log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
}

is_planning() {
  local pid
  [[ " $(echo $(jobs -pr)) " == *" $1 "* ]] || return 1
  for pid in $(processes_under "$1"); do
    [[ "$(ps -ww -o comm= -p "$pid")" != *swiftpm-testing* ]] || return 1
  done
}

start_sound() {
  local job began=$SECONDS
  if [[ -z "$sounds" ]]; then
    trap stop_sounds EXIT
    sounds_began=$SECONDS
  fi
  one_at_a_time > /dev/null 2>&1 &
  job=$!
  sounds="$sounds $job:$run"
  while is_planning "$job"; do
    if (( SECONDS - began >= ${SOUND_START_LIMIT:-90} || SECONDS - sounds_began >= ${SOUND_LIMIT:-360} )); then
      echo "$run was stopped, because its tests had not started after $(( SECONDS - began )) seconds:"
      ps -ww -o pid,ppid,etime,state,command -p "$job" $(processes_under "$job") | cut -c1-200 || true
      stop_job "$job"
      break
    fi
    sleep 0.5
  done
}

running_sounds() {
  local job
  for job in $(jobs -pr); do
    if [[ "$sounds " == *" $job:"* ]]; then
      echo "$job"
    fi
  done
}

stop_job() {
  local pid
  for pid in $(processes_under "$1") "$1"; do
    kill -9 "$pid" 2> /dev/null || true
  done
}

stop_sounds() {
  local job
  for job in $(running_sounds); do
    stop_job "$job"
  done
}

finish_sounds() {
  [[ -n "$sounds" ]] || return 0
  local limit=${SOUND_LIMIT:-360} each name code red=0
  while [[ -n "$(running_sounds)" ]] && (( SECONDS - sounds_began < limit )); do
    sleep 1
  done
  if [[ -n "$(running_sounds)" ]]; then
    red=1
    echo "Sound tests stopped after $limit seconds:"
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
      (set +e; show_what_runs "$$" sound "$limit")
    fi
    stop_sounds
  fi
  for each in $sounds; do
    name=${each#*:}
    code=0
    wait "${each%%:*}" || code=$?
    cat "$RUNNER_TEMP/$name.log" || red=1
    echo "$name ended with $code"
    (( code == 0 )) || red=1
  done
  sounds=''
  trap - EXIT
  (( red == 0 ))
}

legacy_group() {
  log="$RUNNER_TEMP/legacy-frame-tests.log"
  swift test --skip-build --no-parallel --filter "$legacy" 2>&1 | tee "$log"
  legacy_lines | need_lines
}

show_an_early_end() {
  set +e
  local code=$1 began=$2 trace=$3 since report
  since="$(date -v-150S '+%Y-%m-%d %H:%M:%S')"
  echo "The app tests ended before their summary."
  echo "swift test exited with $code. The line saying the tests passed is missing."
  if [[ -s "$trace" ]]; then
    echo "What called exit:"
    head -n 80 "$trace"
  else
    echo "No exit call was recorded. Only the meeting notes tests record one."
  fi
  [[ "${GITHUB_ACTIONS:-}" == true ]] || return
  sleep "${REPORT_WAIT:-30}"
  echo "New crash and memory reports:"
  find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -type f \
    -newer "$began" \( -name '*.ips' -o -name '*.crash' \) 2> /dev/null | head -n 5 |
    while IFS= read -r report; do
      echo "Report $(basename "$report")"
      sudo -n head -c 30000 "$report"
      echo
    done
  echo "What macOS logged about the test process:"
  perl -e 'alarm shift; exec @ARGV' 90 log show --start "$since" --style compact --predicate \
    'process == "swiftpm-testing-helper" OR eventMessage CONTAINS "swiftpm-testing" OR (process == "kernel" AND eventMessage CONTAINS[c] "memorystatus") OR (process == "WindowServer" AND messageType == error)' \
    2>&1 | cut -c1-300 | tail -n 400
}

app_group() {
  local began trace result=(0 0)
  log="$RUNNER_TEMP/${run:-app-tests}.log"
  began="$(mktemp "$RUNNER_TEMP/app-tests-began.XXXXXX")"
  trace="$began.exit"
  RECALL_EXIT_TRACE="$trace" swift_test --no-parallel --filter "${only:-$app}" \
    --skip "${never:-$probes|$legacy}" 2>&1 | tee "$log" || result=("${PIPESTATUS[@]}")
  if ! grep -Eq 'Test run with [0-9]+ tests? .*(passed|failed)' "$log"; then
    (show_an_early_end "${result[0]}" "$began" "$trace") || true
  fi
  (( result[0] == 0 && result[1] == 0 )) || return 1
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log"
}

run_here() {
  [[ "$1" == "$mac" ]] || return 0
  run=$2
  only=$4
  never=$5
  found=true
  if [[ "$run" == sound-* ]]; then
    start_sound
    return
  fi
  finish_sounds
  case "$3" in
    main) main_group ;;
    app) app_group ;;
    *) one_at_a_time ;;
  esac
}

run_mac() {
  local mac=$1 found=false
  division run_here
  finish_sounds
  if [[ "$found" != true ]]; then
    echo "ci.sh: no tests for Mac $mac" >&2
    exit 64
  fi
}

mcp() {
  /usr/bin/python3 scripts/test_mcp_stdio.py "$(swift build --show-bin-path)/recall"
}

run_part() {
  case "$1" in
    groups) print_groups ;;
    division) division print_run ;;
    lines)
      serial_lines
      legacy_lines
      ;;
    quick) quick ;;
    build) build ;;
    main) main_group ;;
    serial) serial_group ;;
    legacy) legacy_group ;;
    app) app_group ;;
    mcp) mcp ;;
    mac-*) run_mac "${1#mac-}" ;;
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
  echo "usage: scripts/ci.sh groups|division|lines|quick|build|main|serial|legacy|app|mcp|mac-<letter>|tests ..." >&2
  exit 64
fi
for part in "$@"; do
  run_part "$part"
done
