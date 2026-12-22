#!/bin/bash
set -u
[ "${RECALL_CLOUD_JOB:-}" = 1 ] || { echo "Only for cloud Macs. Set RECALL_CLOUD_JOB=1 there."; exit 3; }
work=$1
mkdir -p "$work"
cat > "$work/state.swift" <<'SWIFT'
import AppKit
if CommandLine.arguments.count > 1, let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY), let lock = dlsym(login, "SACLockScreenImmediate") {
    print("LOCK ASKED", unsafeBitCast(lock, to: (@convention(c) () -> Int32).self)())
    sleep(6)
}
let session = CGSessionCopyCurrentDictionary() as? [String: Any]
print("STATE asleep \(CGDisplayIsAsleep(CGMainDisplayID())) locked \(session?["CGSSessionScreenIsLocked"] ?? "no") console \(session?[kCGSessionOnConsoleKey as String] ?? "?") displays \(NSScreen.screens.count)")
SWIFT
xcrun swiftc -swift-version 5 "$work/state.swift" -o "$work/state" 2>&1 | grep error: && exit 4
look() { echo "$1 $("$work/state")"; /usr/sbin/screencapture -x "$work/now.png" 2>&1 | head -2; stat -f "  picture bytes %z" "$work/now.png" 2>/dev/null; rm -f "$work/now.png"; }
echo "PROBE $(sw_vers -productVersion)"; sudo -n true 2>/dev/null && echo "sudo yes" || echo "sudo no"
/usr/bin/pmset -g | grep -E "sleep|SleepDisabled"; /usr/sbin/sysadminctl -screenLock status 2>&1 | tail -1
look before
/usr/bin/pmset displaysleepnow; sleep 15; look "display asleep"
/usr/bin/caffeinate -u -t 5; sleep 5; look "display awake"
"$work/state" lock
/usr/bin/caffeinate -u -t 5; sleep 5; look "after lock and a wake"
echo "PROBE END"
