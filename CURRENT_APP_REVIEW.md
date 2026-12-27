# U Player review

## Findings and changes

| Priority | Finding | Change |
| --- | --- | --- |
| High | A seek immediately after rapid track changes could be discarded before the first periodic duration update. The simulator timed out waiting for the next track. | Read the item duration on readiness and check it again on seek. Added an end-of-track regression. |
| High | A lock transition could automatically resume web playback after an explicit pause. | Cancel the transition retry on pause and pass remote play intent back to Swift. Ignore web controls while native owns playback. |
| High | Replacing a staged page could leave the old asset and its task attached to the new song ID. | Cancel warmup and clear the asset when replacing the staged page. |
| Medium | Native skips from artist shelves could navigate the website away from the visible list. Tapping the current paused song could be ignored. | Keep direct shelf selections in the native queue, distinguish deliberate taps from passive updates and resume paused selections. |
| Medium | Switching interfaces reset offline queue mode. | Preserve offline playback across interface changes. |
| Medium | Pressing Play at the end of the last native item could leave it at the end. | Rewind completed items on a new play request from the app or remote control. |
| Performance | The download button checked disk metadata again on view updates. | Track saved IDs, update after save or removal, and reconcile with Files on foreground entry. Validate the actual file again before playback. |
| Performance | Each diagnostic event read and rewrote the playback log. | Append entries, rotate near 24 KB and retain complete lines. Removed repetitive artwork messages. |
| Privacy | Local-only songs could send their local IDs to a remote artwork host. | Suppress thumbnail requests for local-only songs. |

## Performance evidence

A local Swift check compared 5,000 file status checks against cached ID membership using one repeated silent WAV fixture. One run measured 112 ms for file metadata and 1.15 ms for cached membership. This isolates the cost of the lookup. It excludes cache population, rendering and streaming. It cannot establish a change in real-world song startup time.

## Reproduce

From the project directory, with Xcode, XcodeGen, Node.js and Python 3 available, run the following. Choose a simulator ID from the device listing.

```sh
set -e
for test in Tests/*.cjs; do node "$test"; done
for test in Tests/*.sh; do sh "$test"; done
xcrun simctl list devices available
bash Tests/simulator.bash SIMULATOR_UDID
```

The simulator runner copies the source into a temporary project and adds two test targets. It uses a separate review bundle ID and seeds only that test container with silent audio. Run it on a simulator reserved for testing. The UI test resets preferences and replaces the download index of the test app. It does not modify the production app or sign in to a service.

## Remaining verification, in order

1. **Screen-off playback and ad transitions.** On a physical phone, compare local playback with authorized live playback. Lock before and after the first frame. Test automatic advancement through three songs, Next and Previous, elapsed time after seeking, explicit pause, interruptions and Bluetooth disconnect. Classify real ad opportunities as blocked, skipped, muted or audible. A mock ad event cannot certify live behavior.
2. **Live online reliability.** The clean simulator reached YouTube consent. No consent selection or account login was made. Verify live search, catalog changes, authentication, account playlist sync and a real eligible download. Check expired media URLs and loss of connectivity. Browser fallback can pause under lock.
3. **Streaming speed.** Correlate anonymous selection and attempt IDs with first advancing audio. Compare at least 20 cold selections and 20 prepared skips on the same connection. Report median and p95 separately. A fast local file is a poor proxy for an online stream.
4. **Large libraries.** Profile foreground file reconciliation and playlist rendering on a device with hundreds of saved files. Move reconciliation off the main actor if it produces measurable stalls.

## Final run

- Passed all six JavaScript and six Swift shell test suites.
- Passed PlaybackTests.testNativeQueue on an iPhone 16 Pro simulator running iOS 18.6. Covered silent WAV import, play, pause, seek, rapid skips, natural advancement, end-of-queue replay, repeat-all, pause during preparation, offline mode preservation and stop.
- Passed NavigationTests.testNavigation. Exercised Home, Downloads, playback from a saved item, mini-player controls, favorites, expanding, shuffle and repeat buttons, Up Next, collapsing, playlists and switching between interfaces. The UI test exercises buttons and checks selected states. It does not evaluate shuffle randomness.
- The unsigned Release build succeeded. Verified the separate U_Player-Reviewed.ipa archive and the packaged JavaScript files. The archive requires signing. It has not been installed on a physical phone.
- The simulator logged a WebKit process termination watchdog warning during rapid transitions. Neither test failed or crashed on the final run. Recheck if accompanied by a blank web view or lost playback on hardware.
