#!/bin/bash
set -u -o pipefail
app="$1/after/Recall.app/Contents/MacOS/RecallApp"; out="$2"; mkdir -p "$out"
[ "$(sysctl -n kern.hv_vmm_present)" = 1 ] || { echo "Only for virtual Macs."; exit 3; }
p=$(mktemp -d "${TMPDIR:-/tmp}/firstwindow.XXXXXX")
echo "MACOS $(sw_vers -productVersion) CPUS $(sysctl -n hw.ncpu) MEM_GB $(($(sysctl -n hw.memsize)/1073741824)) COMMIT $(git rev-parse --short HEAD^{commit})"
ls -l "$1/after/Recall.app/Contents/Frameworks"; for b in RecallApp recall; do otool -L "$1/after/Recall.app/Contents/MacOS/$b" | grep Span; otool -l "$1/after/Recall.app/Contents/MacOS/$b" | grep -A2 LC_RPATH | grep path; done
python3 -c "import ctypes; ctypes.CDLL('/usr/lib/swift/libswiftCompatibilitySpan.dylib'); print('THE SYSTEM HAS THE LIBRARY')" || echo "THE SYSTEM LACKS THE LIBRARY"
xcrun swiftc -O -swift-version 5 scripts/first-window.swift -o "$p/watch" || exit 1
xcrun swiftc -O -swift-version 5 -parse-as-library scripts/small-window.swift -o "$p/small" || exit 1
quiet() { for _ in $(seq 1 36); do [ "$(sysctl -n vm.loadavg | awk '{print ($2<1.5)}')" = 1 ] && break; sleep 5; done; echo "BEFORE $1 LOAD $(sysctl -n vm.loadavg) $(date +%T)"; ps -Aro %cpu,comm | sed -n 2,5p | sed 's/^/  BUSY /'; }
turn() {
  name="$1-$2"; quiet "$name"
  if [ "$2" = small ]; then "$p/watch" "$name" "$p/small" "$out" 25; pkill -x small
  else
    d="$p/$name"; mkdir -p "$d/data" "$d/models"
    RECALL_DATA_DIR="$d/data" RECALL_MODELS_DIR="$d/models" RECALL_KEYCHAIN_SERVICE="firstwindow.$name.$$" "$p/watch" "$name" "$app" "$out" 25
    screencapture -x "$out/$name.png"; pkill -x RecallApp
  fi
  sleep 4
  [ -f "$out/$name.txt" ] && { echo "  SAMPLE"; sed -n '/Call graph:/,$p' "$out/$name.txt" | head -60 | cut -c1-200; }
}
turn 1 small; turn 2 recall; turn 3 recall; turn 4 small
echo "== SOUND DEVICES"; system_profiler SPAudioDataType | grep -v '^$'
osascript -l JavaScript -e 'ObjC.import("AVFoundation"); const e=$.AVAudioEngine.alloc.init, i=e.inputNode, o=i.outputFormatForBus(0), h=i.inputFormatForBus(0); ["app side",o.sampleRate,o.channelCount,"device side",h.sampleRate,h.channelCount].join(" ")'
echo "== DONE"
