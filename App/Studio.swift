import SwiftUI
import AVFoundation

// Persist on selection, backgrounding and periodic progress, never on every UI tick.
struct ListeningSession: Codable {
    let songs: [Browser.Song]
    let index: Int
    let seconds: Double
    let offline, shuffle: Bool
    let repeatMode: Int
    static let key = "uplayer.listeningSession.v2"

    var valid: Bool {
        songs.indices.contains(index) && seconds.isFinite && seconds >= 0 &&
        songs.allSatisfy { $0.id.range(of:#"^[A-Za-z0-9_-]+$"#,options:.regularExpression) != nil }
    }
}

@MainActor
final class PlaybackJournal: ObservableObject {
    @Published private(set) var samples: [Int] = []
    @Published private(set) var lastIssue = "None"
    @Published private(set) var interruption = "None"
    @Published private(set) var source = "Idle"
    private var start: ContinuousClock.Instant?

    func begin(_ name: String) {
        source = name
        start = .now
    }
    func cancel() { start = nil }
    func advanced() {
        guard let start else { return }
        self.start = nil
        let elapsed = start.duration(to:.now).components
        samples = Array((samples + [Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)]).suffix(50))
    }
    func issue(_ text: String) { lastIssue = text }
    func interrupted(_ text: String) { interruption = text }
    func percentile(_ fraction: Double) -> String {
        guard !samples.isEmpty else { return "—" }
        return "\(samples.sorted()[max(0,Int(ceil(Double(samples.count)*fraction))-1)]) ms"
    }
}

extension Browser {
    func checkpoint() {
        guard UserDefaults.standard.object(forKey:"rememberQueue") as? Bool != false, resumeIndex == nil, selected != nil, track.position.isFinite else { return }
        let state = ListeningSession(songs:queue,index:index,seconds:max(0,track.position),
            offline:offlineQueue,shuffle:shuffle,repeatMode:repeatMode == .all ? 1 : repeatMode == .one ? 2 : 0)
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data,forKey:ListeningSession.key) }
    }

    func restoreSession() {
        guard UserDefaults.standard.object(forKey:"rememberQueue") as? Bool != false, !checkedSession, selected == nil else { return }
        checkedSession = true
        guard let data = UserDefaults.standard.data(forKey:ListeningSession.key),
              let state = try? JSONDecoder().decode(ListeningSession.self,from:data), state.valid else { return }
        let song = state.songs[state.index]
        guard !(state.offline || song.localOnly) || downloads.file(song) != nil else { return }
        index = state.index
        queue = state.songs
        offlineQueue = state.offline
        shuffle = state.shuffle
        repeatMode = state.repeatMode == 1 ? .all : state.repeatMode == 2 ? .one : .off
        resumeIndex = state.index
        track = Track(title:song.title,artist:song.artist,artwork:song.artwork,available:true,
                      position:state.seconds,duration:Double(song.lengthSeconds ?? 0))
        status = "Ready to resume"
    }

    func sleep(after minutes:Int?) {
        if minutes == 0 { resetTransition() }
        sleepTask?.cancel()
        sleepTask = nil
        stopAtEnd = minutes == 0
        sleepDeadline = nil
        guard let minutes, minutes > 0 else { return }
        sleepDeadline = Date().addingTimeInterval(Double(minutes)*60)
        sleepTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(minutes*60)) } catch { return }
            self?.expireSleep()
        }
    }

    func expireSleep() {
        sleep(after:nil)
        if selected != nil { control("toggle",requestedPlay:false) }
        checkpoint()
    }

    func makeDailyMix() -> [Song] {
        let day = Calendar.current.ordinality(of:.day,in:.era,for:Date()) ?? 0
        var seen = Set<String>()
        let pool = (discovery.mix + discovery.weekly + suggestions + preferredSeeds + recent)
            .filter { discovery.taste.allowed($0) && seen.insert(DiscoveryTaste.identity($0)).inserted }
        guard !pool.isEmpty else { return [] }
        let offset = day % pool.count
        return Array((pool.dropFirst(offset) + pool.prefix(offset)).prefix(25))
    }
}

struct SleepChoices: View {
    @ObservedObject var browser: Browser
    var body: some View {
        Menu {
            ForEach([15,30,45,60,90],id:\.self) { minutes in
                Button("\(minutes) minutes") { browser.sleep(after:minutes) }
            }
            Button("End of track") { browser.sleep(after:0) }
            Button("Off") { browser.sleep(after:nil) }
        } label: {
            if let date = browser.sleepDeadline {
                Label("Sleep at " + date.formatted(date:.omitted,time:.shortened),systemImage:"moon.fill")
            } else {
                Label(browser.stopAtEnd ? "Sleep after track" : "Sleep timer",systemImage:"moon")
            }
        }
    }
}

struct StudioSettings: View {
    @ObservedObject var browser: Browser
    @Environment(\.dismiss) private var dismiss
    @AppStorage("preloadNext") private var preload = true
    @AppStorage("musicOnly") private var musicOnly = true
    @AppStorage("rememberQueue") private var remember = true
    @AppStorage("genreSeed") private var genre = ""
    @AppStorage("languageSeed") private var language = ""
    @AppStorage("transitionSeconds") private var overlap = 0.0
    var body: some View {
        NavigationStack {
            Form {
                Section("Playback") {
                    SleepChoices(browser:browser)
                    Toggle("Resume queue on launch",isOn:$remember)
                        .onChange(of:remember) { _,enabled in
                            if enabled { browser.checkpoint() }
                            else { UserDefaults.standard.removeObject(forKey:ListeningSession.key) }
                        }
                    Toggle("Prepare next track on Wi-Fi",isOn:$preload)
                    Toggle("Autoplay suggestions",isOn:$browser.autoplay)
                    Picker("Recommendations",selection:$musicOnly) {
                        Text("Music only").tag(true)
                        Text("Music + videos").tag(false)
                    }.onChange(of:musicOnly) { _,_ in browser.refreshRecommendations() }
                }
                Section {
                    Picker("Transition",selection:$overlap) {
                        Text("Off").tag(0.0)
                        Text("Continuous").tag(-1.0)
                        ForEach([2,4,6,8],id:\.self) { n in Text("Crossfade · \(n)s").tag(Double(n)) }
                    }.onChange(of:overlap) { _,_ in browser.resetTransition() }
                } header: { Text("Saved audio") } footer: {
                    Text("Transitions apply to consecutive saved files in order. Shuffle, repeat one and end-of-track sleep use normal playback.")
                }
                ToneControls()
                Section("Discovery") {
                    TextField("Preferred genre, e.g. soul",text:$genre)
                    TextField("Preferred language, e.g. Persian",text:$language)
                    if !browser.musicMode {
                        Button("Refresh recommendations") { browser.refreshDiscovery(force:true) }.disabled(browser.discovery.fetching)
                    }
                    ForEach(browser.discovery.taste.blocked.sorted(),id:\.self) { artist in
                        Button("Unblock " + artist) {
                            browser.discovery.taste.blocked.remove(artist)
                            browser.discovery.persist()
                            browser.rankSongs()
                        }
                    }
                    Button("Restore dismissed songs (\(browser.discovery.taste.dismissed.count))") {
                        browser.discovery.taste.dismissed = []
                        browser.discovery.persist()
                        browser.rankSongs()
                    }.disabled(browser.discovery.taste.dismissed.isEmpty)
                }
                Section {
                    NavigationLink("Playback diagnostics") { Diagnostics(browser:browser,journal:browser.journal) }
                    LabeledContent("U Player",value:Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0")
                }
            }.navigationTitle("Settings").toolbar { Button("Done") { dismiss() } }
        }.preferredColorScheme(.dark)
    }
}

private struct Diagnostics: View {
    @ObservedObject var browser: Browser
    @ObservedObject var journal: PlaybackJournal
    var body: some View {
        List {
            Section("Playback") {
                ForEach(rows,id:\.0) { row in LabeledContent(row.0,value:row.1) }
            }
            Section {
                ShareLink(item:rows.map { $0.0 + "  " + $0.1 }.joined(separator:"\n")) {
                    Label("Export diagnostics",systemImage:"square.and.arrow.up")
                }
            } footer: {
                Text("Timing measures selection to the first observed playback progress. The report excludes song names, links, account details and tokens.")
            }
        }.navigationTitle("Diagnostics")
    }
    private var rows: [(String,String)] {
        let position = browser.track.position
        let end = browser.native?.currentItem?.loadedTimeRanges.filter { $0.timeRangeValue.start.seconds <= position }.map { CMTimeRangeGetEnd($0.timeRangeValue).seconds }
            .filter { $0.isFinite }.max() ?? position
        return [("Source",journal.source),("State",browser.preparing ? "Preparing" : browser.track.playing ? "Playing" : "Idle or paused"),
                ("Buffered",String(format:"%.1f s",max(0,end-position))),("Queue",String(browser.queue.count)),
                ("Last start",journal.samples.last.map { "\($0) ms" } ?? "—"),
                ("Samples",String(journal.samples.count)),("Median",journal.percentile(0.5)),("95th percentile",journal.percentile(0.95)),
                ("Interruption",journal.interruption),("Last issue",journal.lastIssue),
                ("Last sync",(UserDefaults.standard.object(forKey:"youtubeLastRefresh") as? Date)?.formatted() ?? "Never")]
    }
}

@MainActor
final class SavedTransition {
    private(set) var next: AVPlayer?
    private(set) var url: URL?
    private var fade: Task<Void,Never>?
    private var warmup: Task<Void,Never>?
    private var scheduled = false

    func prepare(_ file:URL) {
        guard url != file else { return }
        cancel()
        url = file
        let player = AVPlayer(url:file)
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        next = player
        warmup = Task { @MainActor [weak player] in
            guard let item = player?.currentItem,
                  let tracks = try? await item.asset.loadTracks(withMediaType:.audio),
                  let track = tracks.first, !Task.isCancelled else { return }
            LocalTone.attach(to:item,track:track)
        }
    }

    func schedule(after current:AVPlayer, remaining:Double) {
        guard !scheduled, let next, next.currentItem?.status == .readyToPlay,
              current.rate == 1, remaining > 0.1, remaining < 2 else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let start = CMTimeAdd(now,CMTime(seconds:remaining,preferredTimescale:48000))
        next.automaticallyWaitsToMinimizeStalling = false
        next.setRate(1,time:.zero,atHostTime:start)
        scheduled = true
    }

    func take(_ file:URL) -> AVPlayer? {
        guard url == file, let player = next, player.currentItem?.status == .readyToPlay else { return nil }
        scheduled = false
        warmup?.cancel()
        warmup = nil
        url = nil
        next = nil
        fade?.cancel()
        fade = nil
        player.volume = 1
        return player
    }

    func blend(from player:AVPlayer, seconds:Double) {
        guard !scheduled, let next, next.currentItem?.status == .readyToPlay, fade == nil, seconds > 0.1,
              let duration = next.currentItem?.duration.seconds, duration.isFinite, duration > seconds + 1 else { return }
        next.volume = 0
        next.play()
        fade = Task { @MainActor [weak player,weak next] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let player, let next {
                let elapsed = start.duration(to:.now).components
                let t = min(1,(Double(elapsed.seconds) + Double(elapsed.attoseconds)*1e-18) / seconds)
                guard next.timeControlStatus == .playing || t < 0.5 else {
                    next.pause()
                    player.volume = 1
                    return
                }
                player.volume = Float(cos(t * .pi / 2))
                next.volume = Float(sin(t * .pi / 2))
                if t >= 1 { return }
                try? await Task.sleep(for:.milliseconds(40))
            }
        }
    }

    func cancel() {
        warmup?.cancel()
        warmup = nil
        scheduled = false
        fade?.cancel()
        fade = nil
        next?.pause()
        next = nil
        url = nil
    }
}

// Local file tap. Immutable gains for each item. Filter state is owned by
// the render callback and preallocated for mono/stereo float PCM.
import MediaToolbox

private final class ToneFilter {
    let low, mid, high: Float
    var bass: (Float,Float) = (0,0)
    var treble: (Float,Float) = (0,0)
    var a: Float = 0
    var b: Float = 0
    var channels = 0
    init(_ gains:[Float]) {
        let peak = max(0,gains.max() ?? 0)
        low = pow(10,(gains[0]-peak)/20)
        mid = pow(10,(gains[1]-peak)/20)
        high = pow(10,(gains[2]-peak)/20)
    }
    func configure(_ format:AudioStreamBasicDescription) {
        channels = 0
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
              format.mSampleRate > 0, (1...2).contains(format.mChannelsPerFrame) else { return }
        channels = Int(format.mChannelsPerFrame)
        a = Float(1 - exp(-2 * Double.pi * 220 / format.mSampleRate))
        b = Float(1 - exp(-2 * Double.pi * 3600 / format.mSampleRate))
        bass = (0,0)
        treble = (0,0)
    }
    func process(_ data:UnsafeMutablePointer<AudioBufferList>, frames:Int) {
        guard channels > 0, frames > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        for i in 0..<buffers.count {
            let buffer = buffers[i]
            let stride = Int(buffer.mNumberChannels)
            guard stride > 0, i+stride <= channels, let raw = buffer.mData else { continue }
            let samples = raw.assumingMemoryBound(to:Float.self)
            for n in 0..<min(frames*stride,Int(buffer.mDataByteSize)/4) {
                let left = i + n % stride == 0
                let x = samples[n]
                var l = left ? bass.0 : bass.1
                var h = left ? treble.0 : treble.1
                l += a * (x-l)
                h += b * (x-h)
                if left { bass.0 = l; treble.0 = h } else { bass.1 = l; treble.1 = h }
                samples[n] = min(1,max(-1,low*l + mid*(h-l) + high*(x-h)))
            }
        }
    }
}

enum LocalTone {
    static func attach(to item:AVPlayerItem, track:AVAssetTrack) {
        let gains = ["eqLow","eqMid","eqHigh"].map { UserDefaults.standard.float(forKey:$0) }
        guard gains.contains(where:{ $0 != 0 }) else { return }
        let instance = Unmanaged.passRetained(ToneFilter(gains))
        var callbacks = MTAudioProcessingTapCallbacks(version:kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo:instance.toOpaque(),init:{ _,info,storage in storage.pointee = info },
            finalize:{ tap in Unmanaged<ToneFilter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare:{ tap,_,format in
                Unmanaged<ToneFilter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().configure(format.pointee)
            },unprepare:nil,process:{ tap,count,_,buffers,produced,flags in
                guard MTAudioProcessingTapGetSourceAudio(tap,count,buffers,flags,nil,produced) == noErr else {
                    produced.pointee = 0
                    return
                }
                Unmanaged<ToneFilter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().process(buffers,frames:produced.pointee)
            })
        var tap:MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault,&callbacks,kMTAudioProcessingTapCreationFlag_PostEffects,&tap) == noErr,
              let tap else { instance.release(); return }
        let params = AVMutableAudioMixInputParameters(track:track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
    }
}

private struct ToneControls: View {
    @AppStorage("eqLow") private var bass = 0.0
    @AppStorage("eqMid") private var mid = 0.0
    @AppStorage("eqHigh") private var high = 0.0
    private func band(_ name:String,_ value:Binding<Double>) -> some View {
        VStack {
            LabeledContent(name,value:String(format:"%+.0f dB",value.wrappedValue))
            Slider(value:value,in:-9...9,step:1).accessibilityLabel(name)
        }
    }
    var body: some View {
        Section {
            band("Bass",$bass)
            band("Midrange",$mid)
            band("Treble",$high)
            Button("Reset equalizer") { bass = 0; mid = 0; high = 0 }
        } header: { Text("Equalizer") } footer: {
            Text("Applies to the next saved track. Positive boosts lower overall gain to preserve headroom.")
        }
    }
}

import CarPlay

// The phone and car must never own competing playback sessions.
@MainActor
final class CarLibraryScene: UIResponder, CPTemplateApplicationSceneDelegate {
    private weak var screen: CPInterfaceController?
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController:CPInterfaceController) {
        screen = interfaceController
        let browser = Browser.shared
        browser.downloads.refreshFiles()
        let songs = browser.downloads.entries.filter { browser.downloads.savedIDs.contains($0.id) }.map(\.song)
        let rows = songs.prefix(80).enumerated().map { index,song in
            let row = CPListItem(text:song.title,detailText:song.artist)
            row.handler = { [weak self] _,finish in
                browser.stopRadio()
                browser.offlineQueue = true
                browser.queue = songs
                browser.play(index)
                self?.screen?.pushTemplate(CPNowPlayingTemplate.shared,animated:true,completion:nil)
                finish()
            }
            return row
        }
        let root = CPListTemplate(title:"Saved music",sections:[CPListSection(items:rows)])
        root.emptyViewTitleVariants = ["No saved songs"]
        root.emptyViewSubtitleVariants = ["Import audio on your iPhone before driving."]
        interfaceController.setRootTemplate(root,animated:false,completion:nil)
    }
    func templateApplicationScene(_ templateApplicationScene:CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        screen = nil
    }
}
