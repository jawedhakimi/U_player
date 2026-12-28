import XCTest
import AVFoundation
@testable import U_player

final class PlaybackTests:XCTestCase {
    @MainActor private func waitUntil(line:Int = #line, _ check: () -> Bool) async throws {
        for _ in 0..<100 {
            if check() { return }
            try await Task.sleep(for:.milliseconds(50))
        }
        throw NSError(domain:"Playback timeout",code:line)
    }

    @MainActor func testNativeQueue() async throws {
        UserDefaults.standard.removeObject(forKey:"useMusicSite")
        UserDefaults.standard.set(3.0,forKey:"eqLow")
        defer { UserDefaults.standard.removeObject(forKey:"eqLow") }
        let b = Browser()
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at:url) }
        let format = AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*10)!
        buffer.frameLength = buffer.frameCapacity
        memset(buffer.floatChannelData![0],0,Int(buffer.frameLength)*4)
        do {
            let file = try AVAudioFile(forWriting:url,settings:format.settings)
            try file.write(from:buffer)
        }
        let songs = (1...3).map { Browser.Song(id:"local-"+UUID().uuidString,title:"Fixture \($0)",artist:"Test") }
        for song in songs {
            await b.downloads.importFile(url,song:song)
            XCTAssertNotNil(b.downloads.file(song),b.downloads.message)
        }
        defer {
            b.stopDownloads()
            for item in b.downloads.entries where songs.contains(item.song) { b.downloads.remove(item) }
        }
        b.offlineQueue = true
        b.queue = songs
        let start = Date()
        b.play(0)
        try await waitUntil { b.native?.timeControlStatus == .playing && b.track.duration > 0 }
        print("Fixture start ms",Int(Date().timeIntervalSince(start)*1000))
        XCTAssertEqual(b.track.duration,10,accuracy:0.1)
        try await waitUntil { !b.journal.samples.isEmpty }
        XCTAssertNotNil(b.native?.currentItem?.audioMix)
        func interrupt(_ type: AVAudioSession.InterruptionType, resume: Bool = false) {
            b.handleInterruption(Notification(name: AVAudioSession.interruptionNotification, userInfo:[
                AVAudioSessionInterruptionTypeKey:type.rawValue,
                AVAudioSessionInterruptionOptionKey:resume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : UInt(0)
            ]))
        }
        interrupt(.began)
        XCTAssertFalse(b.showPause)
        interrupt(.ended,resume:true)
        try await waitUntil { b.native?.timeControlStatus == .playing }
        interrupt(.began)
        interrupt(.ended)
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertFalse(b.showPause)
        interrupt(.began)
        interrupt(.ended,resume:true)
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertFalse(b.showPause)
        b.control("toggle")
        interrupt(.began)
        b.headphonesDisconnected()
        interrupt(.ended,resume:true)
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertFalse(b.showPause)
        b.control("seek",4)
        try await waitUntil { abs((b.native?.currentTime().seconds ?? 0)-4) < 0.1 }
        b.control("toggle")
        try await waitUntil { b.track.position > 4.1 }
        b.checkpoint()
        let resumed = Browser()
        resumed.restoreSession()
        XCTAssertEqual(resumed.queue,songs)
        XCTAssertEqual(resumed.selected,songs[0])
        XCTAssertGreaterThan(resumed.track.position,4)
        XCTAssertFalse(resumed.showPause)
        XCTAssertNil(resumed.native)
        b.sleep(after:0)
        b.step(1,ended:true)
        XCTAssertFalse(b.showPause)
        XCTAssertFalse(b.stopAtEnd)
        XCTAssertEqual(b.selected,songs[0])
        b.control("toggle")
        b.step(1)
        b.step(1)
        b.step(-1)
        try await waitUntil { b.native?.timeControlStatus == .playing }
        XCTAssertEqual(b.selected,songs[1])
        XCTAssertEqual(b.track.duration,10,accuracy:0.1)
        UserDefaults.standard.set(2.0,forKey:"transitionSeconds")
        defer { UserDefaults.standard.removeObject(forKey:"transitionSeconds") }
        b.control("seek",7)
        try await waitUntil { b.selected == songs[2] && b.native?.timeControlStatus == .playing }
        XCTAssertGreaterThan(b.native?.currentTime().seconds ?? 0,0.2)
        UserDefaults.standard.set(-1.0,forKey:"transitionSeconds")
        b.step(-1)
        try await waitUntil { b.selected == songs[1] && b.native?.timeControlStatus == .playing }
        b.control("seek",7)
        try await waitUntil { b.selected == songs[2] && b.native?.timeControlStatus == .playing }
        b.control("seek",9.7)
        try await waitUntil { b.native?.timeControlStatus == .paused && !b.showPause }
        b.control("toggle")
        try await waitUntil { b.native?.timeControlStatus == .playing && b.track.position < 2 }
        b.repeatMode = .all
        b.step(1)
        XCTAssertEqual(b.selected,songs[0])
        b.control("toggle")
        try await waitUntil { !b.preparing }
        XCTAssertFalse(b.showPause)
        b.refreshMode()
        XCTAssertTrue(b.offlineQueue)
        b.stopDownloads()
        XCTAssertNil(b.native)
        XCTAssertNil(b.selected)
    }
}
