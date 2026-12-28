import SwiftUI
import Combine
import WebKit
import AVFoundation
import AVKit
import MediaPlayer

// Short device-local trace. Never persist URLs, song names or request headers.
private let logQueue = DispatchQueue(label:"U_player.playbackLog",qos:.utility)
private func tracePlayback(_ message: String) {
    let time = Date().timeIntervalSince1970
    logQueue.async {
        let path = URL.cachesDirectory.appending(path:"playback.log")
        let entry = Data("\(String(format:"%.3f",time)) \(message)\n".utf8)
        guard let file = try? FileHandle(forUpdating:path) else {
            try? entry.write(to:path,options:.atomic)
            return
        }
        defer { try? file.close() }
        do {
            let size = try file.seekToEnd()
            if size > 24000 {
                try file.seek(toOffset:size - 12000)
                let tail = try file.readToEnd() ?? Data()
                let lines = tail.drop(while:{ $0 != 10 }).dropFirst()
                try (Data(lines) + entry).write(to:path,options:.atomic)
            } else {
                try file.write(contentsOf:entry)
            }
        } catch { return } // Diagnostics must never interrupt playback.
    }
}

// WKUserContentController retains its handlers. Don't keep the entire player
// alive through a web view that it owns.
@MainActor
private final class PlaybackMessages:NSObject,WKScriptMessageHandler {
    weak var owner:Browser?
    init(_ owner:Browser) { self.owner = owner }
    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
        owner?.receivePlayback(message)
    }
}

@main
struct PlayerApp: App {
    var body: some Scene {
        WindowGroup { PlayerScreen().preferredColorScheme(.dark) }
    }
}

@MainActor
final class Browser: NSObject, ObservableObject, WKNavigationDelegate, MPNowPlayingSessionDelegate {
    static let shared = Browser()
    let journal = PlaybackJournal()
    @Published var showStudio = false
    @Published var stopAtEnd = false
    @Published var sleepDeadline: Date?
    var sleepTask: Task<Void,Never>?
    var checkedSession = false
    var resumeIndex: Int?
    @Published var dailyMix: [Song] = []
    private var lastSave = Date.distantPast
    private var recovery: Task<Void,Never>?
    private var recovered = false
    private let transition = SavedTransition()
    @Published var status = "Preparing filter…"
    struct Track: Decodable, Equatable {
        var title = "", artist = "", artwork = ""
        var playing = false, available = false
        var position = 0.0, duration = 0.0
    }
    @Published var track = Track()
    let issues = PassthroughSubject<String, Never>()
    private(set) var siteRules:WKContentRuleList?
    @Published var ready = false
    let firstPage: WKWebView
    let secondPage: WKWebView
    private var useSecond = false
    private var web: WKWebView { useSecond ? secondPage : firstPage }
    private var standby: WKWebView { useSecond ? firstPage : secondPage }
    private var stagedID:String?
    private var stagedReady = false
    private var stagedAsset:AVURLAsset?
    private var assetWarmup:Task<Void,Never>?
    private var stagedAt = Date.distantPast
    private var stagingTask:Task<Void,Never>?
    private var sourceRequest:UUID?

    struct Song: Codable, Identifiable, Equatable {
        static func == (lhs:Song,rhs:Song) -> Bool { lhs.id == rhs.id }
        let id: String
        let title: String
        let artist: String
        var ageDays: Int?
        var views: Int?
        var lengthSeconds: Int?
        var localOnly:Bool { id.hasPrefix("local-") }
        var url: URL { URL(string: "https://m.youtube.com/watch?v=" + id)! }
        var artwork: String { localOnly ? "" : "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg" }
    }
    // These pages are only needed by Classic. A shared controller applies
    // the same rules even if a page is created after compilation finishes.
    private let classicConfig = WKWebViewConfiguration()
    lazy var catalog = WKWebView(frame:.zero,configuration:classicConfig)
    lazy var scout = WKWebView(frame:.zero,configuration:classicConfig)
    lazy var charts = WKWebView(frame:.zero,configuration:classicConfig)
    private var pendingSeek: UUID?
    @Published var discovery = DiscoveryState()
    var discoveryTask: Task<Void,Never>?
    @Published var pendingRadio = false
    var radioRetries = 0
    @Published var results: [Song] = []
    @Published var queue: [Song] = [] { didSet { resetTransition(); updateNowPlaying() } }
    @Published var index = -1
    @Published var searching = false
    @Published var needsConsent = false
    @Published var searchNote = ""
    @Published var expanded = false
    @Published var showQueue = false
    private var searchTask: Task<Void,Never>?
    private var generation = UUID()
    private var manualControl = false
    private var rejected = Set<URL>()
    private var loadingURL: URL?
    @Published private var wantsPlay = false
    private var inAd: Bool { status.hasPrefix("Ad detected") && native == nil }
    var showPause: Bool { preparing || inAd ? wantsPlay : track.playing }
    private var requestedStart: Double = 0
    @Published private(set) var preparing = false
    private var starting = false
    private var endToken: NSObjectProtocol?
    var selected: Song? { queue.indices.contains(index) ? queue[index] : nil }

    let library = LocalLibrary()
    let downloads = Downloads()
    @Published var showDownloads = false
    @Published var offlineQueue = false
    private var playingFile = false
    let youtube = YouTubeSync()
    @Published var showGoogle = false
    @Published var adding: Song?
    @Published var showLibrary = false
    private let cacheURL = URL.cachesDirectory.appending(path:"song-search.json")
    lazy var cache = (try? JSONDecoder().decode(SongCache.self,from:Data(contentsOf:cacheURL))) ?? SongCache()

    @Published var playlistPath: [UUID] = []
    func openPlaylist(_ id:UUID) {
        adding = nil
        playlistPath = [id]
        showLibrary = true
    }

    func playlists(_ song: Song? = nil) {
        playlistPath = []
        adding = song
        showLibrary = true
    }

    func search(_ query: String) {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ready, !q.isEmpty else { return }
        searchTask?.cancel()
        catalog.stopLoading()
        results = cache.lookup(q)
        searching = true
        searchNote = results.isEmpty ? "" : "Saved results · Refreshing…"
        let term = q + " music"
        var parts = URLComponents(string:"https://m.youtube.com/results")!
        parts.queryItems = [URLQueryItem(name:"search_query",value:term)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url = parts.url, let file = Bundle.main.url(forResource:"Search",withExtension:"js"),
              let source = try? String(contentsOf:file,encoding:.utf8) else {
            searchNote = "Search is unavailable. Reinstall the latest build."
            searching = false
            return
        }
        catalog.load(URLRequest(url:url))
        searchTask = Task { @MainActor in
            defer { if !Task.isCancelled { searching = false; needsConsent = false } }
            var attempts = 0
            var latest: [Song] = []
            while attempts < 28 {
                try? await Task.sleep(for:.milliseconds(400))
                guard !Task.isCancelled else { return }
                let host = catalog.url?.host ?? ""
                needsConsent = ["consent.youtube.com","consent.google.com"].contains(host)
                if needsConsent { continue }
                attempts += 1
                guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { continue }
                let response: String? = await withCheckedContinuation { continuation in
                    catalog.callAsyncJavaScript("return " + source.trimmingCharacters(in:.whitespacesAndNewlines) + "(query)",
                        arguments:["query":term],in:nil,in:.page) { result in
                            switch result {
                            case .success(let value): continuation.resume(returning:value as? String)
                            case .failure(let error):
                                print("U_player search script error", (error as NSError).code)
                                continuation.resume(returning:nil)
                            }
                        }
                }
                guard let raw = response,
                    let found = try? JSONDecoder().decode([Song].self,from:Data(raw.utf8)),
                    !found.isEmpty, !Task.isCancelled else { continue }
                let stable = found == latest
                latest = found
                results = found
                searchNote = ""
                if found.count >= 4 || stable { break }
            }
            guard !Task.isCancelled else { return }
            if !latest.isEmpty {
                cache.save(latest,for:q)
                try? JSONEncoder().encode(cache).write(to:cacheURL,options:.atomic)
            } else {
                searchNote = results.isEmpty ? "No results loaded. Check your connection or try a different search." : "Showing saved results · Refresh failed"
            }
        }
    }

    func cancelSearch() {
        searchTask?.cancel()
        catalog.stopLoading()
        needsConsent = false
        searching = false
        searchNote = "Search cancelled"
    }
    @Published private(set) var listening = (try? JSONDecoder().decode(ListeningHistory.self,from:UserDefaults.standard.data(forKey:"playHistory") ?? Data())) ?? ListeningHistory()
    @Published var autoplay = (UserDefaults.standard.object(forKey:"autoSuggest") as? Bool) ?? true {
        didSet {
            if !autoplay {
                stopRadio()
                stagingTask?.cancel()
                stagingTask = nil
            }
            UserDefaults.standard.set(autoplay,forKey:"autoSuggest")
            updateNowPlaying()
        }
    }
    @Published var suggestions: [Song] = []
    private var recorded = false
    private var mixTask: Task<Void,Never>?
    private var relatedTask: Task<Void,Never>?
    let musicRadio = MusicRadio()
    private var musicPicks:[Song] = []
    var musicMode:Bool { UserDefaults.standard.object(forKey:"useMusicSite") as? Bool ?? false }
    private var youtubeMix: [Song] = []
    private var watchRelated: [Song] = []
    var musicOnly:Bool { UserDefaults.standard.object(forKey:"musicOnly") as? Bool ?? true }
    var related: [Song] { musicOnly ? musicPicks : youtubeMix + watchRelated }
    var suggestedSource:String {
        guard let next = suggestions.first else { return "Suggestions" }
        if musicPicks.contains(next) { return "Suggested next · YouTube Music" }
        if youtubeMix.contains(next) { return "Suggested next · YouTube Mix" }
        if watchRelated.contains(next) { return "Suggested next · YouTube" }
        return "Suggested next"
    }

    func prioritized(_ fallback:[Song]) -> [Song] {
        let skipped = listening.plays.prefix(50).filter { $0.skipped == true && ($0.seconds ?? 0) < 15 }.map(\.song)
        return discovery.taste.upNext(related:related,fallback:musicOnly && !discovery.radio ? [] : fallback,excluding:queue + skipped + recent.prefix(10))
    }
    @Published var shuffle = false { didSet { resetTransition() } }
    @Published var repeatMode = RepeatMode.off { didSet { resetTransition(); updateNowPlaying() } }
    enum RepeatMode:String { case off, all, one }
    private var pinnedNext:String?
    var canAdvance: Bool {
        (repeatMode == .all && !queue.isEmpty) || queue.indices.contains(index + 1) || (!offlineQueue && autoplay && !suggestions.isEmpty)
    }

    func stopRadio() {
        offlineQueue = false
        pendingRadio = false
        discovery.radio = false
        discovery.seed = nil
        musicPicks = []
    }

    func rankSongs() {
        if musicOnly && !discovery.radio {
            if !musicMode && selected == nil { rebuildDiscovery() }
            suggestions = Array(prioritized([]).prefix(12))
            updateNowPlaying()
            return
        }
        rebuildDiscovery()
        if discovery.radio { return }
        guard let song = selected ?? recent.first else { suggestions=[]; return }
        let liked = (try? JSONDecoder().decode(Set<String>.self,from:UserDefaults.standard.data(forKey:"likedTracks") ?? Data())) ?? []
        let neighbors = Set(library.lists.filter { $0.songs.contains(song) }.flatMap { $0.songs.map(\.id) })
        let fallback = listening.recommendations(for:song,queue:queue,related:related,
            saved:library.lists.flatMap(\.songs),cached:cache.songs,recent:recent,favorites:liked,neighbors:neighbors,limit:30)
        suggestions = Array(prioritized(fallback).prefix(8))
        updateNowPlaying()
    }

    func refreshMode() {
        expanded = false
        if musicMode {
            if searching { cancelSearch() }
            discoveryTask?.cancel()
            discoveryTask = nil
            discovery.fetching = false
        } else {
            musicRadio.page.stopLoading()
        }
        guard !offlineQueue else { return }
        stopRadio()
        if let selected { loadSuggestions(for:selected,generation:generation) }
    }

    func refreshRecommendations() {
        if let selected, !offlineQueue, !selected.localOnly { loadSuggestions(for:selected,generation:generation) }
        else { rankSongs() }
    }

    private func loadSuggestions(for song:Song, generation id:UUID) {
        mixTask?.cancel()
        relatedTask?.cancel()
        discovery.priorPicks.removeAll()
        youtubeMix = []
        watchRelated = []
        musicPicks = []
        if musicOnly && !discovery.radio {
            rankSongs()
            // The Music queue already supplies the next tracks. Avoid loading
            // another full radio page while the selected song is starting.
            musicRadio.page.stopLoading()
            guard index + 1 >= queue.count else { return }
            mixTask = Task { [weak self, musicRadio] in
                try? await Task.sleep(for:.milliseconds(850))
                guard !Task.isCancelled else { return }
                let tracks = await musicRadio.tracks(song.id)
                guard !Task.isCancelled, let self, self.generation == id else { return }
                tracePlayback("Music radio candidates=\(tracks.count)")
                if !tracks.isEmpty { self.musicPicks = tracks }
                self.rankSongs()
                if self.native?.timeControlStatus == .playing { self.stageNext() }
            }
            return
        }
        rankSongs()
        mixTask = Task { [weak self] in
            let tracks = await YouTubeMix.fetch(song.id)
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.youtubeMix = tracks
            tracePlayback("YouTube Mix candidates=\(tracks.count)")
            self.rankSongs()
        }
        guard let file = Bundle.main.url(forResource:"Search",withExtension:"js"),
              let source = try? String(contentsOf:file,encoding:.utf8) else { return }
        relatedTask = Task { @MainActor in
            for wait in [2,3,6] {
                try? await Task.sleep(for:.seconds(wait))
                guard !Task.isCancelled, generation == id, !musicOnly else { return }
                let raw: String? = await withCheckedContinuation { continuation in
                    web.callAsyncJavaScript("if(new URL(location.href).searchParams.get('v')!==key)return null; return " +
                        source.trimmingCharacters(in:.whitespacesAndNewlines) + "(null)",
                        arguments:["key":song.id],in:nil,in:.page) { result in
                            continuation.resume(returning:(try? result.get()) as? String)
                        }
                }
                guard !Task.isCancelled, generation == id, !musicOnly else { return }
                guard let raw, let songs = try? JSONDecoder().decode([Song].self,from:Data(raw.utf8)),
                      !songs.isEmpty else { continue }
                watchRelated = songs
                rankSongs()
                if songs.count >= 4 { break }
            }
        }
    }

    func enqueue(_ song:Song, next:Bool) {
        if next { pinnedNext = song.id }
        queue.insert(song,at:next ? index + 1 : queue.count)
        suggestions.removeAll { $0 == song }
        updateNowPlaying()
    }

    func playSuggestion(_ song:Song) {
        enqueue(song,next:true)
        step(1)
    }

    func clearHistory() {
        stopRadio()
        discovery.taste.heard.removeAll()
        discovery.taste.weekly = []
        discovery.persist()
        listening = ListeningHistory()
        recent = []
        UserDefaults.standard.removeObject(forKey:"recentSongs")
        UserDefaults.standard.removeObject(forKey:"playHistory")
        rankSongs()
    }

    func choose(_ song: Song) {
        stopRadio()
        queue = autoplay ? [song] : results
        play(queue.firstIndex(of:song) ?? 0)
        expanded = true
    }

    func step(_ delta: Int, ended:Bool = false) {
        guard selected != nil || (index == -1 && delta == 1 && !queue.isEmpty) else { return }
        if ended && stopAtEnd {
            saveFeedback(completed:true)
            expireSleep()
            return
        }
        if ended && repeatMode == .one && selected != nil {
            saveFeedback(completed:true)
            play(index)
            return
        }
        if delta == 1 && index == queue.count-1 && repeatMode == .all && !queue.isEmpty {
            saveFeedback(skipped:!ended,completed:ended)
            if shuffle { queue.shuffle() }
            play(0)
            return
        }
        if delta == 1, index >= 0, index+1 < queue.count {
            let allowed = queue.dropFirst(index+1).filter { discovery.taste.allowed($0) || $0.id == pinnedNext }
            if allowed.count < queue.count - index - 1 { queue = Array(queue.prefix(index+1)) + allowed }
        }
        if delta == 1, shuffle, index >= 0, queue.indices.contains(index+1), queue[index+1].id != pinnedNext {
            queue.swapAt(index+1,Int.random(in:(index+1)..<queue.count))
        }
        if delta == 1, index == queue.count - 1, !offlineQueue, autoplay,
           let song = shuffle ? suggestions.randomElement() : suggestions.first {
            queue.append(song)
        }
        if ended { saveFeedback(completed:true) }
        guard queue.indices.contains(index + delta) else {
            if !musicMode && discovery.radio && autoplay && delta == 1 {
                pendingRadio = true
                refreshDiscovery(force:true)
            }
            return
        }
        if !ended { saveFeedback(skipped:true) }
        play(index + delta)
    }

    // Stage only one predictable next page. It stays suspended, and its
    // callbacks cannot change playback until the user actually advances.
    private func stageNext() {
        guard UserDefaults.standard.object(forKey:"preloadNext") as? Bool != false, !playingFile, !offlineQueue, !shuffle, repeatMode != .one, stagingTask == nil else { return }
        let current = generation
        stagingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for:.milliseconds(250))
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.stagingTask = nil
            guard self.native?.timeControlStatus == .playing, !self.shuffle, self.repeatMode != .one,
                  !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            let next = self.index + 1
            guard let song = self.queue.indices.contains(next) ? self.queue[next] :
                    (self.autoplay ? self.suggestions.first : nil), song != self.selected,
                  song.id != self.stagedID else { return }
            var request = URLRequest(url:song.url)
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
            self.assetWarmup?.cancel()
            self.assetWarmup = nil
            self.stagedAsset = nil
            self.stagedReady = false
            self.stagedID = song.id
            tracePlayback("staging next page")
            self.stagedAt = Date()
            self.standby.load(request)
        }
    }

    func play(_ target: Int, from offset:Double = 0, recovering:Bool = false, prepared:AVPlayer? = nil) {
        guard queue.indices.contains(target) else { return }
        resumeIndex = nil
        recovered = recovering
        recovery?.cancel()
        if prepared == nil { resetTransition() }
        pendingRadio = false
        if discovery.radio { discovery.count += 1 }
        stagingTask?.cancel()
        stagingTask = nil
        assetWarmup?.cancel()
        assetWarmup = nil
        defer { stagedAsset = nil }
        closeMusic(restore:false,keepSession:backgrounded && prepared == nil)
        pinnedNext = nil
        index = target
        let song = queue[target]
        recorded = false
        heardSeconds = 0
        lastSample = nil
        manualControl = false
        requestedStart = offset
        preparing = true
        rejected.removeAll()
        wantsPlay = true
        interruptedGeneration = nil
        resumeToken = nil
        generation = UUID()
        let id = generation
        coverTask?.cancel()
        coverArt = nil
        let local = downloads.file(song)
        let wasLocal = playingFile
        playingFile = local != nil || song.localOnly || offlineQueue
        if !playingFile { loadNowPlayingCover() }
        track = Track(title:song.title,artist:song.artist,artwork:song.artwork,available:true,duration:Double(song.lengthSeconds ?? 0))
        track.position = offset
        journal.begin(playingFile ? "Saved audio" : "Online")
        lastSave = Date()
        checkpoint()
        tracePlayback("selected track")
        status = "Loading"
        activateAudio()
        if playingFile {
            mixTask?.cancel()
            relatedTask?.cancel()
            suggestions = []
            stagedID = nil
            standby.stopLoading()
            web.setAllMediaPlaybackSuspended(true,completionHandler:nil)
            guard let local else { fileFailed(); return }
            if let prepared {
                handoffPlayer = prepared
                starting = true
                begin(prepared,attempt)
            }
            else { prepareCandidate(local,id:attempt) }
            if !offlineQueue && !song.localOnly { loadSuggestions(for:song,generation:id) }
            return
        }
        if wasLocal { web.setAllMediaPlaybackSuspended(false,completionHandler:nil) }
        if offset == 0, stagedID == song.id, Date().timeIntervalSince(stagedAt) < 300,
           let url = standby.url, url.host == "m.youtube.com", url.path == "/watch",
           URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="v"})?.value == song.id,
           stagedReady || !standby.isLoading {
            web.setAllMediaPlaybackSuspended(true,completionHandler:nil)
            useSecond.toggle()
            web.setAllMediaPlaybackSuspended(false,completionHandler:nil)
            tracePlayback("using staged page")
            if let stagedAsset {
                tracePlayback("using preloaded asset")
                prepareCandidate(stagedAsset.url,id:attempt,asset:stagedAsset)
            } else { openMusic() }
        } else {
            if let stagedID {
                tracePlayback(stagedID == song.id ? "staged page unavailable" : "queue changed")
                standby.stopLoading()
            }
            web.load(URLRequest(url:song.url))
        }
        stagedID = nil
        loadSuggestions(for:song,generation:id)
        if !musicMode && discovery.radio && (discovery.mix.count < 6 || discovery.count % 7 == 0) { refreshDiscovery(force:true) }
        Task { @MainActor in
            try? await Task.sleep(for:.seconds(4))
            guard generation == id, native == nil, preparing else { return }
            // If a candidate is buffering, give it the rest of its startup budget.
            if observation != nil { try? await Task.sleep(for:.seconds(5)) }
            guard generation == id, native == nil, preparing else { return }
            closeMusic(restore:false)
            preparing = false
            if !rejected.isEmpty && wantsPlay && !inAd && requestedStart == 0 {
                tracePlayback("native sources exhausted, reloading browser playback")
                track.playing = false
                web.load(URLRequest(url:song.url.appending(queryItems:[URLQueryItem(name:"uplayer_web",value:"1")])))
                return
            }
            tracePlayback("web fallback released")
            web.callAsyncJavaScript("if(location.href.includes(key)) await window.uRelease?.(pos,play)",
                arguments:["key":song.id,"pos":requestedStart,"play":wantsPlay],in:nil,in:.page)
        }
        Task { @MainActor in
            var retried = false
            for wait in [500,750,1250,2000,3000,5000,8000,10000] {
                try? await Task.sleep(for:.milliseconds(wait))
                guard generation == id, native == nil else { return }
                guard web.url?.absoluteString.contains(song.id) == true else { continue }
                if wantsPlay && !track.playing && (preparing || (!manualControl && track.position < 1)) {
                    web.callAsyncJavaScript("""
                        if (!location.href.includes(key)) return;
                        if (!hold && window.uOwner === "preparing") await window.uRelease?.(pos,true);
                        else await window.uStart?.();
                        """,
                        arguments:["key":song.id,"hold":preparing,"pos":requestedStart],in:nil,in:.page) { result in
                            if case .failure(let error) = result { print("U_player start", (error as NSError).code) }
                        }
                }
                if wantsPlay && !preparing && !inAd && wait >= 3000 && !retried && track.position == 0 &&
                    web.url?.query?.contains("uplayer_web=1") != true &&
                    !manualControl && observation == nil && generation == id {
                    retried = true
                    track.playing = false
                    tracePlayback("retrying browser source")
                    web.load(URLRequest(url:song.url.appending(queryItems:[URLQueryItem(name:"uplayer_web",value:"1")])))
                    continue
                }
                if observation == nil && preparing { openMusic() }
            }
            if generation == id && wantsPlay && !inAd && !track.playing && track.position == 0 {
                if discovery.radio && autoplay && radioRetries < 3 && !suggestions.isEmpty {
                    radioRetries += 1
                    step(1)
                } else { status = "Tap play to retry" }
            }
        }
    }


    override init() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        // Both views share the same content controller and filter rules.
        firstPage = WKWebView(frame:.zero,configuration:config)
        secondPage = WKWebView(frame:.zero,configuration:config)
        super.init()
        let resolver = AudioDownloadResolver()
        downloads.resolve = { [weak self] song in
            try await resolver.audio(for:song,current:self?.selected == song ? self?.web : nil)
        }
        tracePlayback("launch")
        firstPage.navigationDelegate = self
        secondPage.navigationDelegate = self
        standby.setAllMediaPlaybackSuspended(true,completionHandler:nil)
        web.allowsBackForwardNavigationGestures = true
        let controller = web.configuration.userContentController
        guard let file = Bundle.main.url(forResource: "Filter", withExtension: "js"),
              let source = try? String(contentsOf: file, encoding: .utf8) else {
            status = "Filter missing · browsing disabled"
            return
        }
        controller.add(PlaybackMessages(self), name: "playback")
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let rules = """
        [
          {
            "trigger": {
              "url-filter": "^https?://([^/]+[.])?doubleclick[.]net/"
            },
            "action": {
              "type": "block"
            }
          },
          {
            "trigger": {
              "url-filter": "^https?://([^/]+[.])?googlesyndication[.]com/"
            },
            "action": {
              "type": "block"
            }
          },
          {
            "trigger": {
              "url-filter": "^https?://([^/]+[.])?googleadservices[.]com/"
            },
            "action": {
              "type": "block"
            }
          },
          {
            "trigger": {
              "url-filter": "/pagead/"
            },
            "action": {
              "type": "block"
            }
          },
          {
            "trigger": {
              "url-filter": "/api/stats/ads"
            },
            "action": {
              "type": "block"
            }
          },
          {
            "trigger": {
              "url-filter": "/youtubei/v1/player/ad_break"
            },
            "action": {
              "type": "block"
            }
          }
        ]
        """
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "AdHosts", encodedContentRuleList: rules) { [weak self] list, _ in
            guard let self else { return }
            guard let list else {
                status = "Filter failed · browsing disabled"
                return
            }
            controller.add(list)
            siteRules = list
            musicRadio.page.configuration.userContentController.add(list)
            ready = true
            status = "Filter active"
            classicConfig.userContentController.add(list)
        }
    }

    private let audioQueue = DispatchQueue(label: "U_player.audio")

    private var resumeToken: UUID?
    private func activateAudio(resuming id: UUID? = nil) {
        let token = UUID()
        resumeToken = id == nil ? nil : token
        audioQueue.async { [weak self] in
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                if let id {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.resumeToken == token, self.generation == id else { return }
                        self.control("toggle",requestedPlay:true)
                    }
                }
            } catch {
                let reason = error.localizedDescription
                DispatchQueue.main.async { [weak self] in self?.issues.send(reason) }
            }
        }
    }

    fileprivate func receivePlayback(_ message: WKScriptMessage) {
        guard !playingFile, resumeIndex == nil else { return }
        if message.webView === standby, message.frameInfo.isMainFrame, let stagedID,
           let url = message.frameInfo.request.url,
           URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="v"})?.value == stagedID,
           (message.body as? [String:Any])?["sourceReady"] as? Bool == true {
            stagedReady = true
            tracePlayback("staged source ready")
            warmNextAsset(stagedID)
            return
        }
        guard resumeIndex == nil, message.webView === web, message.frameInfo.isMainFrame, let key = selected?.id,
              let url = message.frameInfo.request.url, url.scheme == "https",
              ["m.youtube.com","www.youtube.com","youtube.com"].contains(url.host),
              URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="v"})?.value == key else { return }
        if let data = message.body as? [String: Any] {
            if let play = data["remotePlay"] as? Bool, native == nil {
                wantsPlay = play
                manualControl = true
                return
            }
            if data["sourceReady"] as? Bool == true {
                if preparing && native == nil && observation == nil { openMusic() }
            } else if let delta = data["step"] as? Int, native == nil, [-1,1].contains(delta) {
                step(delta,ended:data["ended"] as? Bool == true)
            } else if let error = data["error"] as? String {
                print("U_player", error)
                issues.send(error)
            } else if let log = data["log"] as? String {
                if let event = log.split(separator:" ").first,
                   ["pause","playing","loadedmetadata","ended","Lock"].contains(String(event)) {
                    tracePlayback("web " + event + (log.hasSuffix("hidden") ? " hidden" : ""))
                }

            } else if let json = try? JSONSerialization.data(withJSONObject: data),
                      let next = try? JSONDecoder().decode(Track.self, from: json), next != track, native == nil {
                guard next.available, let song = selected else { return }
                var updated = next
                if preparing || pendingSeek != nil { updated.position = requestedStart }
                if preparing || updated.duration <= 0 || (song.lengthSeconds != nil && updated.duration < track.duration * 0.6) {
                    updated.duration = track.duration
                }
                updated.title = song.title
                updated.artist = song.artist
                updated.artwork = song.artwork
                if track != updated { track = updated }
                if updated.playing && updated.position > 0 { recordPlay(updated.position) }
            }
            return
        }
        guard let value = message.body as? String else { return }
        let leavingAd = inAd && !value.hasPrefix("Ad detected")
        if status != value { status = value }
        if leavingAd && wantsPlay && pendingSeek == nil {
            if preparing && observation == nil { openMusic() }
            web.callAsyncJavaScript("if (new URL(location.href).searchParams.get('v') === key) await window.uStart?.()",
                                    arguments:["key":key],in:nil,in:.page)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === web else { return }
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        // A policy interruption can occur when another app handles a link.
        if failure.domain == "WebKitErrorDomain", failure.code == 102, webView.url != nil { return }
        DispatchQueue.main.async { [weak self] in self?.issues.send(failure.localizedDescription) }
    }

    @Published var native: AVPlayer?
    private var transportObservation: NSKeyValueObservation?
    // Retain the registered player while replacing its item on a locked skip.
    private var handoffPlayer: AVPlayer?
    private var backgrounded = false
    private var retryStartup = false
    private var priming: AVPlayer?
    private var observation: NSKeyValueObservation?
    private var clockToken: Any?
    private var commands: [(MPRemoteCommand, Any)] = []
    private var attempt = UUID()

    // Load only asset metadata, never a second playing AVPlayer. Match the
    // staged page and generation again after every asynchronous operation.
    private func warmNextAsset(_ key:String) {
        guard assetWarmup == nil, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let current = generation
        let page = standby
        assetWarmup = Task { @MainActor [weak self] in
            let urls:[String] = await withCheckedContinuation { continuation in
                page.callAsyncJavaScript(
                    "return new URL(location.href).searchParams.get('v') === key ? window.uSource?.()?.urls : null",
                    arguments:["key":key],in:nil,in:.page) { result in
                        continuation.resume(returning:(try? result.get()) as? [String] ?? [])
                    }
            }
            for url in urls.compactMap({ URL(string:$0) }).filter({
                $0.scheme == "https" && $0.host?.hasSuffix(".googlevideo.com") == true
            }).prefix(2) {
                guard !Task.isCancelled, self?.generation == current, self?.stagedID == key else { return }
                let asset = AVURLAsset(url:url,options:[
                    AVURLAssetAllowsExpensiveNetworkAccessKey:false,
                    AVURLAssetAllowsConstrainedNetworkAccessKey:false
                ])
                guard (try? await asset.load(.isPlayable)) == true else { continue }
                guard !Task.isCancelled, self?.generation == current, self?.stagedID == key else { return }
                self?.stagedAsset = asset
                tracePlayback("next asset ready")
                return
            }
        }
    }

    func openMusic() {
        guard !playingFile, native == nil, observation == nil, sourceRequest == nil else { return }
        let id = UUID()
        attempt = id
        guard let song = selected else { return }
        sourceRequest = id
        web.callAsyncJavaScript("return new URL(location.href).searchParams.get('v') === key ? window.uSource?.() : null",
            arguments:["key":song.id],in:nil,in:.page) { [weak self] result in
            guard let self, id == attempt, native == nil else { return }
            sourceRequest = nil
            guard case .success(let value) = result, let info = value as? [String:Any],
                  let urls = info["urls"] as? [String],
                  let url = urls.compactMap({ URL(string:$0) }).first(where: {
                      $0.scheme == "https" && $0.host?.hasSuffix(".googlevideo.com") == true && !self.rejected.contains($0)
                  }) else {
                if case .success(let value) = result, let data = value as? [String:Any] {
                    let count = (data["urls"] as? [String])?.count ?? 0
                    tracePlayback("sources \(count) blob=\(data["blob"] as? Bool ?? false) mse=\(data["mse"] as? Bool ?? false)")
                } else { tracePlayback("no media yet") }
                return
            }
            tracePlayback("preparing native " + (url.path.contains("manifest") ? "manifest" : "media"))
            prepareCandidate(url,id:id)
        }
    }

    func stopDownloads() {
        guard offlineQueue else { return }
        transition.cancel()
        resumeIndex = nil
        UserDefaults.standard.removeObject(forKey:ListeningSession.key)
        interruptedGeneration = nil
        resumeToken = nil
        generation = UUID()
        wantsPlay = false
        preparing = false
        closeMusic(restore:false)
        index = -1
        queue = []
        track = Track()
        offlineQueue = false
    }

    private func fileFailed() {
        closeMusic(restore:false)
        preparing = false
        wantsPlay = false
        track.playing = false
        issues.send("The saved audio is missing or unreadable. Check Downloads.")
    }

    private func prepareCandidate(_ url:URL,id:UUID,asset:AVURLAsset? = nil) {
        loadingURL = url
        let item = AVPlayerItem(asset:asset ?? AVURLAsset(url:url))
        item.preferredForwardBufferDuration = 3
        let candidate = handoffPlayer ?? AVPlayer()
        candidate.replaceCurrentItem(with:item)
        candidate.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        candidate.isMuted = false
        observation = item.observe(\.status,options:[.initial,.new]) { [weak self] _,_ in
            DispatchQueue.main.async {
                guard let self, id == self.attempt else { return }
                if item.status == .failed {
                    self.journal.issue("Player error " + String((item.error as NSError?)?.code ?? 0))
                    tracePlayback("native failure \((item.error as NSError?)?.code ?? 0), HTTP \(item.errorLog()?.events.last?.errorStatusCode ?? 0)")
                    self.tryAlternate(id)
                } else if item.status == .readyToPlay && self.native == nil && !self.starting {
                    tracePlayback("item ready")
                    self.starting = true
                    self.begin(candidate,id)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+8) { [weak self] in
            guard let self, id == self.attempt, self.native == nil else { return }
            self.tryAlternate(id)
        }
    }

    private func tryAlternate(_ id: UUID) {
        guard id == attempt else { return }
        if playingFile { fileFailed(); return }
        if let loadingURL { rejected.insert(loadingURL) }
        closeMusic(keepSession:handoffPlayer != nil)
        openMusic()
    }

    private func begin(_ player: AVPlayer, _ id: UUID) {
        Task { @MainActor [self] in
            do {
                guard let item = player.currentItem else { return }
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                guard id == attempt else { return }
                guard !tracks.isEmpty else { tryAlternate(id); return }
                if playingFile, let audio = tracks.first, item.audioMix == nil { LocalTone.attach(to:item,track:audio) }
                for stream in item.tracks where stream.assetTrack?.mediaType == .video { stream.isEnabled = false }
                let pos = preparing ? requestedStart : track.position
                if pos > 0 { await player.seek(to: CMTime(seconds: pos, preferredTimescale: 600), toleranceBefore:.zero,toleranceAfter:.zero) }
                guard id == attempt else { return }
                // Keep locked handoffs primed. Foreground playback can let
                // AVPlayer buffer once as part of play() instead.
                if backgrounded && wantsPlay && preparing && player.rate == 0 {
                    priming = player
                    let ready = await player.preroll(atRate:1)
                    guard id == attempt else { return }
                    priming = nil
                    tracePlayback("decoder primed=\(ready)")
                }
                native = player
                handoffPlayer = nil
                if !playingFile {
                    do {
                        _ = try await web.evaluateJavaScript("window.uTransfer(null,false); true")
                        guard id == attempt else { return }
                        await web.setAllMediaPlaybackSuspended(true)
                    } catch {
                        if id == attempt {
                            closeMusic(restore:false)
                            preparing = false
                            web.callAsyncJavaScript("await window.uRelease?.(pos,play)",arguments:["pos":requestedStart,"play":wantsPlay],in:nil,in:.page)
                        }
                        return
                    }
                }
                guard id == attempt else { return }
                if preparing && requestedStart != pos {
                    await player.seek(to:CMTime(seconds:requestedStart,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
                    guard id == attempt else { return }
                }
                // The first timer tick can arrive after a user or remote seek.
                let seconds = item.duration.seconds
                if seconds.isFinite, seconds > 0 { track.duration = seconds }
                preparing = false
                observeEnd(item, id)
                if nowSession == nil {
                    let session = MPNowPlayingSession(players:[player])
                    session.automaticallyPublishesNowPlayingInfo = false
                    session.delegate = self
                    nowSession = session
                    installCommands()
                } else {
                    tracePlayback("retained Now Playing session")
                }
                updateNowPlaying()
                transportObservation = player.observe(\.timeControlStatus,options:[.new]) { [weak self] player,_ in
                    let state = player.timeControlStatus.rawValue
                    let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
                    let time = player.currentTime().seconds
                    Task { @MainActor in
                        guard self?.attempt == id else { return }
                        self?.recovery?.cancel()
                        if state == AVPlayer.TimeControlStatus.waitingToPlayAtSpecifiedRate.rawValue {
                            self?.resetTransition()
                            self?.watchStall()
                        }
                        if state == AVPlayer.TimeControlStatus.playing.rawValue {
                            self?.retryStartup = false
                            self?.stageNext()
                        }
                        self?.updateNowPlaying()
                        tracePlayback("native state=\(state) at=\(time) wait=\(reason)")
                    }
                }
                activateNowPlaying()
                if wantsPlay {
                    retryStartup = true
                    scheduleStartupCheck(player,id:id,position:pos)
                    player.play()
                    DispatchQueue.main.asyncAfter(deadline:.now()+7) { [self] in
                        guard id == self.attempt, self.wantsPlay,
                              player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                              abs(player.currentTime().seconds - pos) < 0.1 else { return }
                        self.tryAlternate(id)
                    }
                }
                tracePlayback("native started")
                observeTime(player)
            } catch { tryAlternate(id) }
        }
    }

    // A player handoff can move directly from waiting to paused before
    // audio starts. Retry once, only for this item and the original play intent.
    private func scheduleStartupCheck(_ player:AVPlayer,id:UUID,position:Double) {
        let startedInBackground = backgrounded
        Task { @MainActor [weak self,weak player] in
            try? await Task.sleep(for:.milliseconds(350))
            guard let self, let player, attempt == id, native === player, retryStartup else { return }
            retryStartup = false
            guard backgrounded == startedInBackground, wantsPlay, !manualControl, pendingSeek == nil,
                  player.timeControlStatus == .paused, player.currentItem?.status == .readyToPlay,
                  abs(player.currentTime().seconds - position) < 0.1 else { return }
            tracePlayback("retry paused start")
            activateNowPlaying()
            player.play()
        }
    }

    func cancelStartupRetry() { retryStartup = false }

    private var interruptedGeneration: UUID?

    func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue:raw) else { return }
        switch type {
        case .began:
            journal.interrupted("Audio interrupted")
            if resumeToken != nil { interruptedGeneration = generation; resumeToken = nil }
            cancelStartupRetry()
            guard selected != nil, wantsPlay, interruptedGeneration == nil else { return }
            control("toggle", requestedPlay:false)
            interruptedGeneration = generation
        case .ended:
            guard interruptedGeneration == generation else { return }
            interruptedGeneration = nil
            let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            guard AVAudioSession.InterruptionOptions(rawValue:flags).contains(.shouldResume) else { return }
            journal.interrupted("Resume requested")
            activateAudio(resuming:generation)
        @unknown default: break
        }
    }

    func headphonesDisconnected() {
        journal.interrupted("Audio route disconnected")
        interruptedGeneration = nil
        resumeToken = nil
        cancelStartupRetry()
        if wantsPlay { control("toggle", requestedPlay:false) }
    }

    private func observeEnd(_ item: AVPlayerItem, _ id: UUID) {
        endToken = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object:item, queue:.main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.attempt == id else { return }
                self.retryStartup = false
                self.track.playing = false
                self.wantsPlay = false
                if self.playingFile && self.advancePrepared() { return }
                self.step(1,ended:true)
            }
        }
    }

    private func observeTime(_ player: AVPlayer) {
        let id = attempt
        clockToken = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.attempt == id, self.native === player, self.pendingSeek == nil else { return }
                // A queued observer callback may predate the most recent seek.
                let seconds = player.currentTime().seconds
                guard seconds.isFinite else { return }
                if seconds > 0 && player.rate > 0 { self.recordPlay(seconds) }
                var next = self.track
                if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 { next.duration = duration }
                next.position = seconds
                next.playing = player.timeControlStatus != .paused
                let changedDuration = self.track.duration != next.duration
                if self.track != next { self.track = next }
                if changedDuration { self.updateNowPlaying() }
                if self.playingFile && player.rate > 0 { self.prepareTransition(next.duration - seconds) }
            }
        }
    }

    func closeMusic(restore: Bool = true, keepSession:Bool = false) {
        retryStartup = false
        pendingSeek = nil
        if let endToken { NotificationCenter.default.removeObserver(endToken) }
        endToken = nil
        attempt = UUID()
        sourceRequest = nil
        observation = nil
        transportObservation = nil
        priming?.cancelPendingPrerolls()
        priming = nil
        starting = false
        loadingURL = nil
        guard let player = native ?? handoffPlayer else { return }
        let resume = wantsPlay
        let position = player.currentTime().seconds
        player.pause()
        if let clockToken { player.removeTimeObserver(clockToken) }
        clockToken = nil
        native = nil
        if keepSession, nowSession != nil {
            handoffPlayer = player
        } else {
            handoffPlayer = nil
            for (command, token) in commands { command.removeTarget(token) }
            commands.removeAll()
            nowSession?.delegate = nil
            nowSession = nil
        }
        guard !playingFile else { return }
        web.setAllMediaPlaybackSuspended(false,completionHandler:nil)
        guard restore, handoffPlayer == nil else { return }
        web.callAsyncJavaScript("await window.uTransfer(pos,play,'web')", arguments: ["pos": position.isFinite ? position : track.position, "play":resume], in:nil, in:.page)
    }

    private var nowSession: MPNowPlayingSession?

    private func activateNowPlaying() {
        guard let session = nowSession, !session.isActive, session.canBecomeActive else { return }
        session.becomeActiveIfPossible { active in
            Task { @MainActor in tracePlayback("Now Playing activated=\(active)") }
        }
    }

    nonisolated func nowPlayingSessionDidChangeCanBecomeActive(_ session: MPNowPlayingSession) {
        Task { @MainActor in
            if self.nowSession === session && self.wantsPlay { self.activateNowPlaying() }
        }
    }

    nonisolated func nowPlayingSessionDidChangeActive(_ session: MPNowPlayingSession) {
        Task { @MainActor in
            if self.nowSession === session { tracePlayback("Now Playing active=\(session.isActive)") }
        }
    }

    private func installCommands() {
        guard let center = nowSession?.remoteCommandCenter else { return }
        let actions: [(MPRemoteCommand,Bool?)] = [
            (center.playCommand,true),(center.pauseCommand,false),(center.togglePlayPauseCommand,nil)
        ]
        for (command, play) in actions {
            command.isEnabled = true
            let token = command.addTarget { [weak self] _ in
                Task { @MainActor in
                    self?.control("toggle", requestedPlay:play)
                }
                return .success
            }
            commands.append((command, token))
        }
        for (command, delta) in [(center.nextTrackCommand,1),(center.previousTrackCommand,-1)] {
            let token = command.addTarget { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    tracePlayback("remote step=\(delta) next=\(self.canAdvance) background=\(self.backgrounded)")
                    self.step(delta)
                }
                return .success
            }
            commands.append((command, token))
        }
        let seek = center.changePlaybackPositionCommand
        commands.append((seek, seek.addTarget { [weak self] event in
            guard let request = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = request.positionTime
            Task { @MainActor in self?.control("seek", seconds) }
            return .success
        }))
    }

    @Published private(set) var recent: [Song] = (try? JSONDecoder().decode([Song].self, from:UserDefaults.standard.data(forKey:"recentSongs") ?? Data())) ?? []
    private var coverArt: MPMediaItemArtwork?
    private var coverTask: Task<Void,Never>?

    private var heardSeconds = 0.0
    private var lastSample: Double?

    private func saveFeedback(skipped:Bool = false, completed:Bool = false) {
        guard recorded, !listening.plays.isEmpty else { return }
        listening.feedback(seconds:heardSeconds,skipped:skipped,completed:completed)
        UserDefaults.standard.set(try? JSONEncoder().encode(listening),forKey:"playHistory")
    }

    private func recordPlay(_ position:Double) {
        journal.advanced()
        if Date().timeIntervalSince(lastSave) > 10 { lastSave = Date(); checkpoint() }
        // Count actual progress, excluding seeks and paused time.
        let delta = position - (lastSample ?? 0)
        lastSample = position
        if delta > 0 && delta < 3 {
            let previous = heardSeconds
            heardSeconds += delta
            if previous < 30 && heardSeconds >= 30 { saveFeedback() }
        }
        guard let song = selected, !song.localOnly, !recorded else { return }
        recorded = true
        radioRetries = 0
        discovery.taste.mark(song)
        discovery.persist()
        listening.record(song)
        UserDefaults.standard.set(try? JSONEncoder().encode(listening),forKey:"playHistory")
        recent = [song] + recent.filter { $0 != song }.prefix(49)
        dailyMix = makeDailyMix()
        UserDefaults.standard.set(try? JSONEncoder().encode(recent),forKey:"recentSongs")
    }

    private func loadNowPlayingCover() {
        guard let song = selected, let url = URL(string:song.artwork) else { return }
        coverTask = Task { @MainActor in
            let request = URLRequest(url:url,cachePolicy:.returnCacheDataElseLoad,timeoutInterval:12)
            guard let (data,_) = try? await CoverStorage.session.data(for:request),
                  !Task.isCancelled, selected == song, let image = UIImage(data:data) else { return }
            let side = min(image.size.width,image.size.height)
            let square = UIGraphicsImageRenderer(size:CGSize(width:side,height:side)).image { _ in
                image.draw(at:CGPoint(x:(side-image.size.width)/2,y:(side-image.size.height)/2))
            }
            coverArt = MPMediaItemArtwork(boundsSize:square.size) { _ in square }
            updateNowPlaying()
        }
    }

    func updateNowPlaying() {
        guard let native else { return }
        guard let center = nowSession?.remoteCommandCenter else { return }
        center.nextTrackCommand.isEnabled = canAdvance
        center.previousTrackCommand.isEnabled = index > 0
        var info: [String:Any] = [
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count + (autoplay && !offlineQueue ? suggestions.count : 0),
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
        ]
        if let coverArt { info[MPMediaItemPropertyArtwork] = coverArt }
        let duration = native.currentItem?.duration.seconds ?? .nan
        let total = duration.isFinite && duration > 0 ? duration : track.duration
        let elapsed = native.currentTime().seconds
        if total > 0 { info[MPMediaItemPropertyPlaybackDuration] = total }
        center.changePlaybackPositionCommand.isEnabled = total > 0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed.isFinite ? max(0,elapsed) : track.position
        info[MPNowPlayingInfoPropertyPlaybackRate] = native.timeControlStatus == .playing ? native.rate : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        nowSession?.nowPlayingInfoCenter.nowPlayingInfo = info
    }

    private func applyPlaybackIntent(_ player:AVPlayer) {
        guard wantsPlay else { player.pause(); return }
        if let end = player.currentItem?.duration.seconds, end.isFinite, end > 0,
           player.currentTime().seconds >= end {
            player.seek(to:.zero)
        }
        player.play()
    }

    func control(_ action: String, _ value: Double = 0, requestedPlay: Bool? = nil) {
        retryStartup = false
        transition.cancel()
        native?.volume = 1
        if let saved = resumeIndex {
            if action == "toggle", requestedPlay != false {
                guard ready || offlineQueue || selected?.localOnly == true else {
                    issues.send("The player is still starting. Try again in a moment.")
                    return
                }
                play(saved,from:track.position)
            } else if action == "seek", value.isFinite { track.position = max(0,value) }
            return
        }
        if action == "toggle", status == "Tap play to retry", requestedPlay != false {
            play(index,from:track.position)
            return
        }
        if action == "toggle" {
            pendingRadio = false
            manualControl = true
            interruptedGeneration = nil
            resumeToken = nil
            wantsPlay = requestedPlay ?? ((preparing || inAd) ? !wantsPlay : !(native.map { $0.timeControlStatus != .paused } ?? track.playing))
            if !wantsPlay { journal.cancel(); checkpoint(); recovery?.cancel() }
        }
        if action == "seek" {
            if let seconds = native?.currentItem?.duration.seconds, seconds.isFinite, seconds > 0,
               track.duration != seconds { track.duration = seconds }
            guard value.isFinite, track.duration > 0 else { return }
            track.position = min(track.duration,max(0,value))
            lastSample = track.position
            requestedStart = track.position
        }
        if inAd && action == "toggle" {
            web.callAsyncJavaScript("await window.uControl(play ? 'play' : 'pause',0)",
                                    arguments:["play":wantsPlay],in:nil,in:.page)
            return
        }
        if preparing { if !wantsPlay { handoffPlayer?.pause() }; return }
        if let native {
            if action == "toggle" {
                applyPlaybackIntent(native)
                track.playing = native.timeControlStatus != .paused
            } else if action == "seek" {
                let token = UUID()
                pendingSeek = token
                native.seek(to: CMTime(seconds:requestedStart,preferredTimescale:600), toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.pendingSeek == token else { return }
                        self.pendingSeek = nil
                        self.updateNowPlaying()
                    }
                }
            }
            if wantsPlay && action == "toggle" { activateNowPlaying() }
            return
        }
        if playingFile { if wantsPlay && action == "toggle" { play(index) }; return }
        let token = UUID()
        if action == "seek" { pendingSeek = token }
        guard let song = selected else { return }
        let current = generation
        let command = action == "toggle" ? (wantsPlay ? "play" : "pause") : action
        web.callAsyncJavaScript("""
            if (new URL(location.href).searchParams.get("v") !== key ||
                typeof window.uControl !== "function" || window.uOwner !== "web") return false;
            return await window.uControl(command,seconds);
            """, arguments:["key":song.id,"command":command,"seconds":requestedStart],
            in:nil,in:.page) { [weak self] result in
            guard let self, self.generation == current, self.native == nil else { return }
            if action == "seek" && self.pendingSeek != token { return }
            if self.pendingSeek == token { self.pendingSeek = nil }
            if case .success(let value) = result, value as? Bool == true { return }
            if case .failure(let error) = result {
                tracePlayback("web command failure code=\((error as NSError).code)")
            }
            guard action != "toggle" || self.wantsPlay == (command == "play") else { return }
            self.track.playing = false
            if command == "pause" {
                self.web.pauseAllMediaPlayback(completionHandler:nil)
            } else if self.wantsPlay {
                let position = self.track.position
                self.play(self.index)
                self.requestedStart = position
            } else {
                self.status = "Tap play to retry"
            }
        }
    }

    func report(_ phase: ScenePhase) {
        backgrounded = phase != .active
        if backgrounded { checkpoint() }
        tracePlayback("\(phase) \(native == nil ? "web" : "native") playing=\(track.playing) position=\(Int(track.position))")
        if let session = nowSession {
            tracePlayback("Now Playing phase active=\(session.isActive) eligible=\(session.canBecomeActive)")
            if wantsPlay { activateNowPlaying() }
        }
        if phase == .inactive, native == nil, preparing { openMusic() }
        web.requestMediaPlaybackState { state in
            tracePlayback("WebKit state \(state.rawValue)")
        }
    }
}

struct Page: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct SongRow: View {
    let song: Browser.Song
    var body: some View {
        HStack(spacing:12) {
            CachedCover(url:URL(string:song.artwork)) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { Color.gray.opacity(0.25) }
            }
            .frame(width:50,height:50).clipShape(RoundedRectangle(cornerRadius:6))
            VStack(alignment:.leading,spacing:4) {
                Text(song.title).font(.headline).foregroundStyle(.white)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength:0)
        }.contentShape(Rectangle())
    }
}

struct PlayerScreen: View {
    @AppStorage("useMusicSite") private var hybrid = false
    @StateObject private var browser = Browser.shared
    @AppStorage("likedTracks") private var likes = Data()
    @Environment(\.scenePhase) private var phase
    @State private var issue = ""
    @State private var showingIssue = false
    var body: some View {
        ZStack {
            Page(web:browser.musicRadio.page).allowsHitTesting(false).accessibilityHidden(true)
            Page(web:browser.firstPage).allowsHitTesting(false).accessibilityHidden(true)
            Page(web:browser.secondPage).allowsHitTesting(false).accessibilityHidden(true)
            if hybrid {
                HybridShell(browser:browser)
            } else {
                Page(web:browser.catalog).allowsHitTesting(browser.needsConsent).accessibilityHidden(!browser.needsConsent).zIndex(browser.needsConsent ? 3 : 0)
                Page(web:browser.charts).allowsHitTesting(false).accessibilityHidden(true)
                Page(web:browser.scout).allowsHitTesting(false).accessibilityHidden(true)
                MusicShell(browser:browser,library:browser.library)
            }
            if browser.expanded {
                MusicPanel(browser:browser) { browser.expanded=false }
                    .transition(.move(edge:.bottom)).zIndex(1)
            }
        }
        .animation(.snappy(duration:0.3),value:browser.expanded)
        .onChange(of:browser.queue) { _,_ in browser.checkpoint() }
        .onChange(of:hybrid) { _,_ in browser.refreshMode() }
        .overlay(alignment:.topTrailing) {
            if browser.needsConsent {
                Button("Cancel") { browser.cancelSearch() }.buttonStyle(.borderedProminent).tint(.black).padding()
            }
        }
        .onAppear { browser.restoreSession() }
        .sheet(isPresented:$browser.showStudio) { StudioSettings(browser:browser) }
        .sheet(isPresented:$browser.showDownloads) {
            DownloadsView(browser:browser,store:browser.downloads,library:browser.library)
        }
        .onChange(of:likes) { _,_ in browser.downloads.sync(browser.library,likes:likes) }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
            browser.handleInterruption(note)
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { note in
            if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                browser.headphonesDisconnected()
            }
        }
        .onReceive(browser.library.$lists.dropFirst()) { _ in
            Task { @MainActor in
                browser.downloads.sync(browser.library,likes:likes)
                browser.dailyMix = browser.makeDailyMix()
            }
        }
        .sheet(isPresented:$browser.showGoogle) {
            GoogleSettings(sync:browser.youtube,library:browser.library)
        }
        .sheet(isPresented:$browser.showLibrary) {
            LibrarySheet(browser:browser,library:browser.library)
        }
        .sheet(isPresented:$browser.showQueue) {
            NavigationStack {
                List {
                    if !browser.queue.isEmpty {
                        DownloadAction(store:browser.downloads,songs:browser.queue,playlist:true)
                    }
                    Toggle("Autoplay suggestions",isOn:$browser.autoplay).tint(.green)
                    if browser.discovery.radio {
                        Button("End Discovery after this queue") { browser.stopRadio(); browser.autoplay=false; browser.rankSongs() }
                    }
                    ForEach(browser.queue.indices,id:\.self) { i in
                        Button {
                            if browser.index != i { browser.play(i) }
                            browser.showQueue=false
                            browser.expanded=true
                        } label: {
                            HStack {
                                SongRow(song:browser.queue[i])
                                if i == browser.index { Image(systemName:"waveform").foregroundStyle(.red) }
                            }
                        }
                    }
                    if !browser.suggestions.isEmpty {
                        Section(browser.autoplay ? browser.suggestedSource : "Suggestions") {
                            ForEach(browser.suggestions) { song in
                                Button {
                                    browser.playSuggestion(song)
                                    browser.showQueue=false
                                    browser.expanded=true
                                } label: { SongRow(song:song) }.contextMenu { FeedbackButtons(browser:browser,song:song) }
                            }
                        }
                    }
                }.navigationTitle("Up Next").toolbar { Button("Done") { browser.showQueue=false } }
            }.preferredColorScheme(.dark)
        }
        .tint(.white)
        .onChange(of:phase,initial:true) { _,next in
            browser.report(next)
            if next == .active {
                browser.downloads.refreshFiles()
                browser.downloads.sync(browser.library,likes:likes)
                browser.dailyMix = browser.makeDailyMix()
            }
            if !hybrid && next == .active && browser.discovery.radio && browser.discovery.mix.count < 6 { browser.refreshDiscovery() }
            if next == .active && UserDefaults.standard.object(forKey:"googleAutoSync") as? Bool != false {
                Task { await browser.youtube.sync(browser.library,automatic:true) }
            }
        }
        .onReceive(browser.issues.receive(on:DispatchQueue.main)) { message in
            issue=message
            showingIssue=true
        }
        .alert("Playback",isPresented:$showingIssue) { Button("OK") {} } message: { Text(issue) }
    }
}

struct SystemVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volume = MPVolumeView()
        volume.tintColor = .white
        volume.subviews.compactMap { $0 as? UISlider }.forEach { $0.isContinuous = true }
        return volume
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

struct RouteButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .systemPink
        return picker
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// Keep the presented menu independent of half-second playhead updates.
private struct PlaybackMenu: View, Equatable {
    let browser:Browser
    let song:Browser.Song?
    let browse:()->Void
    static func == (lhs:Self,rhs:Self) -> Bool { lhs.browser === rhs.browser && lhs.song == rhs.song }
    var body:some View {
        Menu {
            if let song {
                FeedbackButtons(browser:browser,song:song)
                if !browser.musicMode { Button("Start discovery radio",systemImage:"dot.radiowaves.left.and.right") { browser.startRadio(seed:song) } }
            }
            SleepChoices(browser:browser)
            Button("Settings",systemImage:"slider.horizontal.3") { browser.showStudio = true }
            Button("Downloads",systemImage:"arrow.down.circle") { browser.showDownloads = true }
            Button("Minimize player", systemImage:"magnifyingglass", action:browse)
            if let song {
                Button("Add to playlist",systemImage:"text.badge.plus") { browser.playlists(song) }
            }
            if let url = song?.url { ShareLink(item:url) }
        } label: {
            Image(systemName:"ellipsis").frame(width:32,height:32).background(.white.opacity(0.17),in:Circle())
        }.accessibilityLabel("Track options")
    }
}

private struct PlayerPill:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.padding(.horizontal,15).frame(height:38)
            .background(.white.opacity(configuration.isPressed ? 0.24 : 0.11),in:Capsule())
    }
}

private struct TransportStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration:0.1),value:configuration.isPressed)
    }
}

struct MusicPanel: View {
    @ObservedObject var browser: Browser
    let browse: () -> Void
    @GestureState private var pull: CGFloat = 0
    @State private var scrollY: CGFloat = 0
    @State private var scrub: Double?
    @AppStorage("likedTracks") private var liked = Data()
    private var track: Browser.Track { browser.track }
    private var key: String { browser.selected?.url.absoluteString ?? track.title }
    private var favorites: Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: liked)) ?? [] }

    private func time(_ seconds: Double) -> String {
        let n = Int(max(0, min(seconds, 99999999)))
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let ink = Color(red:0.025,green:0.055,blue:0.06)
            CachedCover(url: URL(string: track.artwork)) { phase in
                ZStack(alignment:.top) {
                    LinearGradient(colors:[Color(red:0.12,green:0.24,blue:0.26),ink],startPoint:.top,endPoint:.bottom)
                    if let image = phase.image {
                        image.resizable().scaledToFill().frame(width:width,height:height)
                            .clipped().blur(radius:55).opacity(0.42)
                        image.resizable().scaledToFill()
                            .frame(width:width,height:height * 0.68 + geo.safeAreaInsets.top)
                            .clipped().offset(y:-geo.safeAreaInsets.top)
                            .mask(LinearGradient(stops:[.init(color:.black,location:0.62),.init(color:.clear,location:1)],startPoint:.top,endPoint:.bottom))
                    }
                    LinearGradient(colors:[.black.opacity(0.42),.clear,.clear,ink.opacity(0.78),ink],startPoint:.top,endPoint:.bottom)
                }.frame(width:width,height:height)
                 .overlay {
                    ScrollView(showsIndicators:false) {
                        VStack(spacing:0) {
                            HStack {
                                Button(action:browse) {
                                    Image(systemName:"chevron.down").frame(width:44,height:44)
                                }.accessibilityLabel("Minimize player")
                                Spacer()
                                RouteButton().frame(width:44,height:44)
                                PlaybackMenu(browser:browser,song:browser.selected,browse:browse).equatable()
                            }.font(.title3)
                            Color.clear.frame(minHeight:120).contentShape(Rectangle())
                                .onTapGesture(count:2) {
                                    guard browser.selected != nil else { return }
                                    var set = favorites
                                    set.insert(key)
                                    liked = (try? JSONEncoder().encode(set)) ?? liked
                                    browser.rankSongs()
                                }
                                .simultaneousGesture(DragGesture(minimumDistance:32).onEnded { value in
                                    let dx = value.translation.width
                                    if abs(dx) > 65 && abs(dx) > 1.6 * abs(value.translation.height) {
                                        browser.step(dx < 0 ? 1 : -1)
                                    }
                                })
                            if track.available {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(track.title.isEmpty ? "Now Playing" : track.title).font(.title2.bold())
                                    Text(track.artist.isEmpty ? "YouTube" : track.artist)
                                        .font(.subheadline).foregroundStyle(.white.opacity(0.72))
                                }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                                ScrollView(.horizontal,showsIndicators:false) {
                                    HStack(spacing:8) {
                                        Button {
                                            var set = favorites
                                            if !set.insert(key).inserted { set.remove(key) }
                                            liked = (try? JSONEncoder().encode(set)) ?? liked
                                            browser.rankSongs()
                                        } label: {
                                            Image(systemName:favorites.contains(key) ? "hand.thumbsup.fill":"hand.thumbsup")
                                        }.accessibilityLabel(favorites.contains(key) ? "Remove favorite" : "Favorite")
                                        Button { browser.playlists(browser.selected) } label: { Label("Save",systemImage:"text.badge.plus") }
                                        if let song = browser.selected {
                                            DownloadAction(store:browser.downloads,songs:[song],playlist:false)
                                        }
                                        if let song = browser.selected, !song.localOnly { ShareLink(item:song.url) }
                                    }.font(.subheadline.weight(.semibold)).buttonStyle(PlayerPill())
                                }.padding(.top,20)
                                VStack(spacing:0) {
                                    SeekBar(position:track.position,duration:track.duration,preview:$scrub) {
                                        browser.control("seek",$0)
                                    }
                                    .onChange(of:browser.selected?.id) { _,_ in scrub = nil }
                                    HStack {
                                        Text(time(scrub ?? track.position))
                                        Spacer()
                                        Text(track.duration > 0 ? time(track.duration) : "LIVE")
                                    }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.72))
                                }.padding(.top,6)
                                HStack(spacing:0) {
                                Button { browser.shuffle.toggle() } label: {
                                    Image(systemName:"shuffle").frame(width:40,height:44)
                                }.foregroundStyle(browser.shuffle ? Color.pink : .white)
                                    .accessibilityLabel("Shuffle").accessibilityValue(browser.shuffle ? "On":"Off")
                                Spacer()
                                Button { browser.step(-1) } label: { Image(systemName:"backward.end.fill").frame(width:44,height:44) }
                                    .disabled(browser.index<=0).accessibilityLabel("Previous track")
                                Spacer()
                                Button { browser.control("toggle") } label: {
                                    Image(systemName:browser.showPause ? "pause.fill" : "play.fill")
                                        .font(.system(size:29)).foregroundStyle(.black).frame(width:70,height:70).background(.white,in:Circle())
                                }.accessibilityLabel(browser.showPause ? "Pause":"Play")
                                Spacer()
                                Button { browser.step(1) } label: { Image(systemName:"forward.end.fill").frame(width:44,height:44) }
                                    .disabled(!browser.canAdvance).accessibilityLabel("Next track")
                                Spacer()
                                Button {
                                    switch browser.repeatMode {
                                    case .off: browser.repeatMode = .all
                                    case .all: browser.repeatMode = .one
                                    case .one: browser.repeatMode = .off
                                    }
                                } label: {
                                    Image(systemName:browser.repeatMode == .one ? "repeat.1":"repeat").frame(width:40,height:44)
                                }.foregroundStyle(browser.repeatMode == .off ? Color.white : .pink)
                                    .accessibilityLabel("Repeat").accessibilityValue(browser.repeatMode.rawValue)
                                }.font(.system(size:24)).buttonStyle(TransportStyle()).padding(.vertical,10)
                                HStack {
                                    Image(systemName:"speaker.fill")
                                    SystemVolume().frame(height:30)
                                    Image(systemName:"speaker.wave.3.fill")
                                }.font(.caption).foregroundStyle(.white.opacity(0.7))
                                Button { browser.showQueue=true } label: {
                                    VStack(spacing:8) {
                                        Capsule().fill(.white.opacity(0.25)).frame(width:32,height:5)
                                        Text("Up Next").font(.subheadline.bold())
                                    }.frame(maxWidth:.infinity,minHeight:52)
                                }
                                if browser.preparing || browser.status == "Tap play to retry" {
                                    Text(browser.preparing ? (browser.showPause ? "Preparing audio…" : "Paused") : browser.status).font(.caption)
                                }
                            } else {
                                Button("Choose a song",action:browse).buttonStyle(.bordered)
                            }
                        }.padding(.horizontal,20).frame(minHeight:height)
                         .background(GeometryReader { content in
                             Color.clear.preference(key:PlayerScrollPosition.self,
                                 value:content.frame(in:.named("playerScroll")).minY)
                         })
                    }
                    .coordinateSpace(name:"playerScroll")
                    .onPreferenceChange(PlayerScrollPosition.self) { scrollY = $0 }
                    .scrollBounceBehavior(.basedOnSize)
                 }
            }.foregroundStyle(.white).tint(.white)
        }
        .background(Color.black.ignoresSafeArea())
        .contentShape(Rectangle())
        .offset(y:pull)
        .simultaneousGesture(DragGesture(minimumDistance:12,coordinateSpace:.global)
            .updating($pull) { drag, offset, _ in
                let dy = drag.translation.height
                guard scrollY >= -1, dy > abs(drag.translation.width)*1.3, scrub == nil else { return }
                offset = max(0,dy - max(0,scrollY))
            }.onEnded { drag in
                let dy = drag.translation.height
                guard scrollY >= -1, scrub == nil, dy > abs(drag.translation.width)*1.3 else { return }
                if dy > 85 || (dy > 32 && drag.predictedEndTranslation.height > 155) { browse() }
            })
        .animation(.snappy(duration:0.25),value:pull == 0)
    }
}

struct SeekBar: View {
    let position: Double
    let duration: Double
    @Binding var preview: Double?
    let seek: (Double) -> Void

    private var displayed: Double { min(max(0,preview ?? position),duration) }

    var body: some View {
        GeometryReader { geo in
            let length = max(1,geo.size.width)
            let x = length * displayed / max(duration,0.001)
            let height: CGFloat = 4
            ZStack(alignment:.leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height:height)
                Capsule().fill(.white).frame(width:x,height:height)
                if preview != nil { Circle().fill(.white).frame(width:14,height:14).offset(x:x-7) }
            }
            .frame(width:length,height:44,alignment:.leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                .onChanged { touch in
                    preview = min(max(touch.location.x / length,0),1) * duration
                }
                .onEnded { touch in
                    let target = min(max(touch.location.x / length,0),1) * duration
                    seek(target)
                    preview = nil
                })
        }
        .frame(height:44)
        .disabled(duration <= 0)
        .accessibilityElement(children:.ignore)
        .transaction { $0.animation = nil }
        .accessibilityLabel("Position")
        .accessibilityIdentifier("songTimeline")
        .accessibilityValue(String(format:"%d:%02d",Int(displayed)/60,Int(displayed)%60))
        .accessibilityAdjustableAction { direction in
            seek(min(duration,max(0,displayed + (direction == .increment ? 10 : -10))))
        }
    }
}

private struct PlayerScrollPosition: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:()->CGFloat) { value = nextValue() }
}

struct SongSearch: View {
    @ObservedObject var browser: Browser
    @Binding var query: String
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing:12) {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search songs and artists", text:$query)
                        .focused($typing).submitLabel(.search).onSubmit { browser.search(query) }
                    if !query.isEmpty {
                        Button {
                            browser.cancelSearch()
                            query = ""
                            browser.results = []
                            browser.searchNote = ""
                            typing = true
                        } label: {
                            Image(systemName:"xmark.circle.fill")
                                .foregroundStyle(.secondary).frame(width:36,height:36)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("Clear search")
                    }
                    if browser.searching { ProgressView() }
                    else if !query.isEmpty {
                        Button { browser.search(query); typing = false } label: { Image(systemName:"arrow.right.circle.fill") }
                            .accessibilityLabel("Search")
                    }
                }.disabled(!browser.ready).padding(12).background(.white.opacity(0.1),in:Capsule()).padding(.horizontal)
                if browser.results.isEmpty {
                    Spacer()
                    Image(systemName:"music.note.list").font(.system(size:44)).foregroundStyle(.secondary)
                    Text(browser.searching ? "Searching…" : browser.ready ? "Find your next song" : browser.status).font(.title3.bold())
                    Text(browser.searchNote.isEmpty ? "Search by song or artist to start a queue." : browser.searchNote)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    Spacer()
                } else {
                    if !browser.searchNote.isEmpty { Text(browser.searchNote).font(.caption).foregroundStyle(.secondary) }
                    List(browser.results) { song in
                        HStack {
                            Button { typing=false; browser.choose(song) } label: { SongRow(song:song) }.buttonStyle(.plain)
                            Menu {
                                Button("Add to playlist",systemImage:"text.badge.plus") { browser.playlists(song) }
                                if browser.selected != nil {
                                    Button("Play next", systemImage:"text.insert") { browser.enqueue(song,next:true) }
                                    Button("Add to queue", systemImage:"text.append") { browser.enqueue(song,next:false) }
                                }
                            } label: { Image(systemName:"ellipsis").frame(width:36,height:44) }
                        }.listRowSeparator(.hidden)
                    }.listStyle(.plain).scrollDismissesKeyboard(.immediately)
                }
        }
        .safeAreaPadding(.bottom,135)
    }
}

extension Browser {
    func resetTransition() {
        transition.cancel()
        native?.volume = 1
    }
    private var upcomingFile:URL? {
        guard playingFile, !stopAtEnd, !shuffle, repeatMode != .one, queue.indices.contains(index+1), discovery.taste.allowed(queue[index+1]),
              UserDefaults.standard.double(forKey:"transitionSeconds") != 0 else { return nil }
        return downloads.file(queue[index+1])
    }
    private func prepareTransition(_ remaining:Double) {
        guard remaining.isFinite, remaining < 12, let native else { return }
        guard let file = upcomingFile else { transition.cancel(); native.volume = 1; return }
        transition.prepare(file)
        let fade = UserDefaults.standard.double(forKey:"transitionSeconds")
        if fade < 0 { transition.schedule(after:native,remaining:remaining) }
        else if remaining <= fade { transition.blend(from:native,seconds:remaining) }
    }
    private func advancePrepared() -> Bool {
        guard let file = upcomingFile, let player = transition.take(file) else { transition.cancel(); return false }
        saveFeedback(completed:true)
        play(index+1,prepared:player)
        return true
    }
    private func watchStall() {
        guard !playingFile, !recovered, wantsPlay, track.position > 0 else { return }
        let current = generation
        let before = track.position
        recovery = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            guard let self, self.generation == current, self.wantsPlay, self.pendingSeek == nil,
                  self.native?.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  abs(self.track.position-before) < 0.5 else { return }
            self.journal.issue("Playback stalled · retried once")
            self.play(self.index,from:before,recovering:true)
        }
    }
}
