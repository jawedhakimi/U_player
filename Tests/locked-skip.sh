#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{
cat <<'SWIFT'
import Foundation
enum State { case paused, playing, waiting, readyToPlay }
@MainActor final class AVPlayer {
    var timeControlStatus = State.paused
    var currentItem:AVPlayer? { self }
    var status = State.readyToPlay
    var seconds = 0.0
    func currentTime() -> AVPlayer { self }
    var starts = 0
    func play() { starts += 1 }
}
@MainActor final class Harness {
    var native:AVPlayer? = AVPlayer()
    var retryStartup = true, wantsPlay = true, backgrounded = true, manualControl = false
    var attempt = UUID(), pendingSeek:UUID?
    func activateNowPlaying() {}
    func tracePlayback(_ message:String) {}
    func start() { scheduleStartupCheck(native!,id:attempt,position:0) }
SWIFT
sed -n '/^    private func scheduleStartupCheck/,/^    func cancelStartupRetry/p' App/Player.swift
cat <<'SWIFT'
}
let cases = (0..<9).map { _ in Harness() }
for test in cases { test.start() }
cases[1].wantsPlay = false
cases[2].attempt = UUID()
cases[3].native?.seconds = 2
cases[4].native?.timeControlStatus = .waiting
cases[5].cancelStartupRetry()
cases[6].backgrounded = false
cases[7].pendingSeek = UUID()
cases[8].manualControl = true
cases[0].start()
try await Task.sleep(for:.milliseconds(600))
precondition(cases[0].native?.starts == 1)
precondition(cases.dropFirst().allSatisfy { $0.native?.starts == 0 })
print("Passed locked skip retry, stale item, pause, interruption, buffering and seek guards")
SWIFT
} > "$work/check.swift"
swift -swift-version 6 -module-cache-path "$work/modules" "$work/check.swift"
