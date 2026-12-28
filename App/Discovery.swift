import SwiftUI
import WebKit

struct DiscoveryTaste: Codable {
    typealias Song = Browser.Song
    var heard = Set<String>()
    var dismissed = Set<String>()
    var blocked = Set<String>()
    var week = ""
    var weekly: [Song] = []
    var pool: [Song] = []
    var refreshed: Date?
    var rotation = 0

    static func normalize(_ value:String) -> String {
        value.folding(options:[.diacriticInsensitive,.caseInsensitive],locale:.current)
            .lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator:" ")
    }
    static func artist(_ song:Song) -> String {
        let name = normalize(song.artist).replacingOccurrences(of:" topic",with:"")
            .replacingOccurrences(of:"vevo",with:"").trimmingCharacters(in:.whitespaces)
        return name == "youtube" ? "" : name
    }
    static func identity(_ song:Song) -> String {
        let name = artist(song)
        let omitted:Set<String> = ["official","music","video","audio","lyrics","lyric","hd","4k","visualizer"]
        var parts = normalize(song.title).split(separator:" ").map(String.init).filter { !omitted.contains($0) }
        if parts.isEmpty { return song.id }
        let artistParts = name.split(separator:" ").map(String.init)
        if !name.isEmpty && parts.starts(with:artistParts) && parts.count > artistParts.count { parts.removeFirst(artistParts.count) }
        return name + "|" + parts.joined(separator:" ")
    }
    mutating func mark(_ song:Song) {
        heard.insert(song.id)
        heard.insert(Self.identity(song))
    }
    func allowed(_ song:Song) -> Bool {
        !dismissed.contains(Self.identity(song)) && !blocked.contains(Self.artist(song))
    }
    func unseen(_ song:Song) -> Bool {
        allowed(song) && !heard.contains(song.id) && !heard.contains(Self.identity(song))
    }
    func upNext(related:[Song],fallback:[Song],excluding:[Song]) -> [Song] {
        var ids = Set(excluding.map(\.id))
        var keys = Set(excluding.map(Self.identity))
        return (related.filter(unseen) + fallback).filter { song in
            guard allowed(song), (45...900).contains(song.lengthSeconds ?? 180),
                  !song.title.isEmpty, !ids.contains(song.id),
                  !keys.contains(Self.identity(song)) else { return false }
            let title = song.title.lowercased()
            guard !["full album","hour mix","podcast","interview","tutorial","reaction","compilation","news","shorts"].contains(where:title.contains) else { return false }
            ids.insert(song.id)
            keys.insert(Self.identity(song))
            return true
        }
    }

    // A repeating twenty-song pattern targets 12 similar, 5 familiar and 3 exploratory.
    static func blend(_ candidates:[Song],known:Set<String>,explore:Set<String>,offset:Int) -> [Song] {
        var groups = [[Song](),[Song](),[Song]()]
        for song in candidates {
            let artist = Self.artist(song)
            let group = known.contains(artist) ? 1 : (explore.contains(song.id) ? 2 : 0)
            groups[group].append(song)
        }
        let pattern = [0,1,0,2,0,1,0,0,1,0,2,0,0,1,0,0,2,0,1,0]
        var picks = [Song]()
        var last = ""
        for i in 0..<min(60,candidates.count) {
            let preferred = pattern[(offset+i)%pattern.count]
            let order = [preferred,0,1,2]
            guard let group = order.first(where:{ !groups[$0].isEmpty }) else { break }
            let j = groups[group].firstIndex { Self.artist($0) != last } ?? 0
            let pick = groups[group].remove(at:j)
            picks.append(pick)
            last = Self.artist(pick)
        }
        return picks
    }
}

struct DiscoveryState {
    typealias Song = Browser.Song
    var taste = (try? JSONDecoder().decode(DiscoveryTaste.self,from:UserDefaults.standard.data(forKey:"discoveryTaste") ?? Data())) ?? DiscoveryTaste()
    var radio = false
    var seed: Song?
    var fetching = false
    var note = ""
    var mix:[Song] = []
    var artists:[Song] = []
    var gems:[Song] = []
    var releases:[Song] = []
    var explore:[Song] = []
    var because:[Song] = []
    var weekly:[Song] = []
    var adventurous = Set<String>()
    var priorPicks = Set<String>()
    var count = 0
    var title = ""
    var weeklyKey:String {
        let calendar = Calendar(identifier:.iso8601)
        let now = Date()
        return "\(calendar.component(.yearForWeekOfYear,from:now))-\(calendar.component(.weekOfYear,from:now))"
    }
    mutating func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(taste),forKey:"discoveryTaste")
    }
}

@MainActor
extension Browser {
    var preferredSeeds:[Song] {
        let likes = (try? JSONDecoder().decode(Set<String>.self,from:UserDefaults.standard.data(forKey:"likedTracks") ?? Data())) ?? []
        var weights = [String:Int]()
        let saved = library.lists.flatMap(\.songs)
        let seeds = recent + saved + listening.plays.prefix(100).map(\.song)
        for play in listening.plays.prefix(100) {
            let key = DiscoveryTaste.artist(play.song)
            let skip = play.skipped == true && (play.seconds ?? 0) < 15
            weights[key,default:0] += skip ? -5 : (play.completed == true || (play.seconds ?? 0) >= 30 ? 4 : 1)
        }
        var seen = Set<String>()
        var unique = [Song]()
        for song in seeds where discovery.taste.allowed(song) {
            let key = DiscoveryTaste.artist(song)
            if likes.contains(song.url.absoluteString) { weights[key,default:0] += 5 }
            if !key.isEmpty && seen.insert(key).inserted { unique.append(song) }
        }
        return unique.sorted { weights[DiscoveryTaste.artist($0),default:0] > weights[DiscoveryTaste.artist($1),default:0] }
    }

    func rebuildDiscovery() {
        var state = discovery
        let seeds = preferredSeeds
        let seed = state.seed ?? selected ?? seeds.first ?? recent.first
        let known = Set(seeds.map(DiscoveryTaste.artist))
        let saved = library.lists.flatMap(\.songs)
        let excluded = Set((state.radio ? queue : []).map(DiscoveryTaste.identity))
        var seen = excluded
        let savedIDs = Set(saved.map(\.id))
        if let seed { seen.insert(DiscoveryTaste.identity(seed)) }
        let pool = (related + state.taste.pool + cache.songs + results + saved).filter { song in
            guard state.taste.unseen(song), !song.title.isEmpty,
                  song.lengthSeconds.map({ (45...900).contains($0) }) ?? true else { return false }
            let title = song.title.lowercased()
            guard !["full album","hour mix","podcast","interview","tutorial","reaction","compilation"].contains(where:title.contains) else { return false }
            return seen.insert(DiscoveryTaste.identity(song)).inserted
        }
        let loved = (try? JSONDecoder().decode(Set<String>.self,from:UserDefaults.standard.data(forKey:"likedTracks") ?? Data())) ?? []
        var ranked: [Song]
        if let seed {
            let neighbors = Set(library.lists.filter { $0.songs.contains(seed) }.flatMap { $0.songs.map(\.id) })
            let fromPage = Set(related.map(\.id))
            ranked = listening.recommendations(for:seed,queue:[],related:pool.filter {fromPage.contains($0.id)},
                saved:[],cached:pool,recent:[],favorites:loved,neighbors:neighbors,limit:100,
                savedIDsOverride:savedIDs)
        } else { ranked = pool }
        if !state.priorPicks.isEmpty {
            ranked = ranked.filter { !state.priorPicks.contains($0.id) } + ranked.filter { state.priorPicks.contains($0.id) }
        }
        var novel = Set<String>()
        state.artists = ranked.filter {
            let artist = DiscoveryTaste.artist($0)
            return !artist.isEmpty && !known.contains(artist) && novel.insert(artist).inserted
        }
        state.title = seed?.title ?? ""
        state.because = seed == nil ? [] : Array(ranked.prefix(12))
        state.gems = ranked.filter { ($0.views ?? Int.max) < 250000 }.sorted { ($0.views ?? 0) < ($1.views ?? 0) }
        state.releases = ranked.filter { ($0.ageDays ?? Int.max) <= 90 && (known.isEmpty || known.contains(DiscoveryTaste.artist($0))) }.sorted { ($0.ageDays ?? 0) < ($1.ageDays ?? 0) }
        state.explore = ranked.filter { state.adventurous.contains($0.id) && !known.contains(DiscoveryTaste.artist($0)) }
        if state.explore.isEmpty { state.explore = Array(state.artists.suffix(10).reversed()) }
        let exploreIDs = Set(state.explore.map(\.id))
        state.mix = DiscoveryTaste.blend(ranked,known:known,explore:exploreIDs,offset:state.count)
        if state.radio && state.priorPicks.isEmpty {
            state.mix = prioritized(state.mix)
        }
        if state.taste.week != state.weeklyKey {
            state.taste.weekly = []
            state.taste.week = state.weeklyKey
        }
        var weeklyKeys = Set(state.taste.weekly.map(DiscoveryTaste.identity))
        if state.taste.weekly.count < 30 {
            for song in state.mix where state.taste.weekly.count < 30 && weeklyKeys.insert(DiscoveryTaste.identity(song)).inserted {
                state.taste.weekly.append(song)
            }
        }
        state.weekly = state.taste.weekly.filter { state.taste.unseen($0) && !excluded.contains(DiscoveryTaste.identity($0)) }
        discovery = state
        dailyMix = makeDailyMix()
        if state.radio { suggestions = Array(state.mix.prefix(8)); updateNowPlaying() }
    }

    func prepareDiscovery() {
        for song in recent + listening.plays.map(\.song) { discovery.taste.mark(song) }
        rankSongs()
        discovery.persist()
    }

    func catalogSongs(_ term:String,on page:WKWebView,source:String) async -> [Song] {
        var url = URLComponents(string:"https://m.youtube.com/results")!
        url.queryItems = [URLQueryItem(name:"search_query",value:term),URLQueryItem(name:"hl",value:"en")]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        page.load(URLRequest(url:url.url!))
        for _ in 0..<14 {
            try? await Task.sleep(for:.milliseconds(450))
            guard !Task.isCancelled else { return [] }
            if page.url?.host?.hasPrefix("consent.") == true { return [] }
            guard page.url?.path == "/results" else { continue }
            let raw:String? = await withCheckedContinuation { continuation in
                page.callAsyncJavaScript("return " + source.trimmingCharacters(in:.whitespacesAndNewlines) + "(query)",
                    arguments:["query":term],in:nil,in:.page) { result in
                    continuation.resume(returning:(try? result.get()) as? String)
                }
            }
            guard let raw, let songs = try? JSONDecoder().decode([Song].self,from:Data(raw.utf8)),
                  !songs.isEmpty, !Task.isCancelled else { continue }
            return songs
        }
        return []
    }

    func refreshDiscovery(force:Bool = false) {
        guard !musicMode, ready, !discovery.fetching else { return }
        if !force, discovery.mix.count >= 12, let last = discovery.taste.refreshed,
           Date().timeIntervalSince(last) < 3600 { return }
        guard let file = Bundle.main.url(forResource:"Search",withExtension:"js"),
              let source = try? String(contentsOf:file,encoding:.utf8) else { return }
        let seeds = preferredSeeds
        let n = discovery.taste.rotation
        let fallback = ["Afghan pop","Persian pop","acoustic pop","indie soul"]
        let anchor = discovery.seed ?? selected ?? seeds.first
        func artistName(_ song:Song?) -> String {
            guard let song, !DiscoveryTaste.artist(song).isEmpty else { return fallback[n % fallback.count] }
            return String(song.artist.replacingOccurrences(of:" - Topic",with:"").prefix(70))
        }
        let artist = artistName(anchor)
        let alternate = artistName(seeds.isEmpty ? nil : seeds[n % seeds.count])
        let broad = ["indie pop","world music","acoustic soul","dance pop","alternative R&B"]
        let year = Calendar.current.component(.year,from:Date())
        let directions = ["similar artists","collaborations","acoustic sessions","new singles","radio mix"]
        let preference = ["genreSeed","languageSeed"].compactMap { UserDefaults.standard.string(forKey:$0) }.joined(separator:" ").prefix(90)
        let searches = ["\(artist) \(directions[n % directions.count]) official music", "\(alternate) new songs \(year)",
                        "\(artist) music official audio", "\(broad[n % broad.count]) emerging artists official audio"].map { $0 + " " + preference }
        discovery.fetching = true
        discovery.note = ""
        discovery.taste.rotation += 1
        discoveryTask = Task { @MainActor in
            var any = false
            for (idx,term) in searches.enumerated() {
                guard !Task.isCancelled else { return }
                let songs = await catalogSongs(term,on:scout,source:source)
                guard !Task.isCancelled else { return }
                if scout.url?.host?.hasPrefix("consent.") == true {
                    discovery.note = "Complete YouTube consent in Search, then refresh."
                    break
                }
                if !songs.isEmpty {
                    any = true
                    if idx == 3 { discovery.adventurous = Set(songs.map(\.id)) }
                    var seen = Set<String>()
                    discovery.taste.pool = Array((songs + discovery.taste.pool).filter {seen.insert($0.id).inserted}.prefix(240))
                    rebuildDiscovery()
                    if pendingRadio && !discovery.mix.isEmpty { playFresh() }
                }
            }
            discovery.fetching = false
            if any { discovery.taste.refreshed = Date() }
            if !any && discovery.note.isEmpty { discovery.note = "Couldn’t load new tracks. Check your connection and refresh." }
            if pendingRadio {
                pendingRadio = false
                discovery.radio = false
                issues.send("No more unheard tracks were found. Try another artist or refresh Discovery.")
            }
            discovery.persist()
        }
    }

    func refreshPicks() {
        discovery.priorPicks = Set(discovery.mix.prefix(8).map(\.id))
        rebuildDiscovery()
        refreshDiscovery(force:true)
    }

    func startRadio(seed:Song? = nil) {
        guard !musicMode, ready else { return }
        if discovery.radio { discovery.priorPicks = Set(discovery.mix.prefix(8).map(\.id)) }
        discovery.seed = seed
        discovery.count = 0
        discovery.radio = true
        autoplay = true
        rebuildDiscovery()
        pendingRadio = true
        if !discovery.mix.isEmpty { playFresh() }
        refreshDiscovery(force:true)
    }

    func playFresh() {
        guard let song = discovery.mix.first else { return }
        pendingRadio = false
        if !discovery.radio || selected == nil || discovery.count == 0 {
            queue = [song]
            play(0)
        } else {
            queue.append(song)
            play(queue.count-1)
        }
        expanded = true
    }

    func reject(_ song:Song,artist:Bool) {
        if artist { discovery.taste.blocked.insert(DiscoveryTaste.artist(song)) }
        else { discovery.taste.dismissed.insert(DiscoveryTaste.identity(song)) }
        discovery.persist()
        rankSongs()
        dailyMix = makeDailyMix()
        if selected == song {
            if canAdvance { step(1) }
            if selected == song { control("toggle",requestedPlay:false) }
        }
    }
}

struct FeedbackButtons: View {
    let browser:Browser
    let song: Browser.Song
    var body: some View {
        Button("Not for me",systemImage:"hand.thumbsdown") { browser.reject(song,artist:false) }
        if !DiscoveryTaste.artist(song).isEmpty {
            Button("Don’t recommend this artist",systemImage:"person.slash") { browser.reject(song,artist:true) }
        }
    }
}

struct DiscoveryBar: View {
    @ObservedObject var browser:Browser
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                Button {
                    if browser.pendingRadio { browser.stopRadio(); browser.rankSongs() }
                    else if browser.discovery.radio && browser.selected != nil {
                        browser.control("toggle")
                    } else { browser.startRadio() }
                } label: {
                    let active = browser.discovery.radio && browser.selected != nil && !browser.pendingRadio
                    HStack {
                        Image(systemName:active && browser.showPause ? "pause.fill":"play.fill")
                        Text(active ? "Your Radio" : browser.pendingRadio ? "Cancel discovery" : "Play Discovery").bold()
                        Spacer()
                        Image(systemName:"waveform")
                    }.padding(.horizontal,18).frame(height:50)
                     .background(LinearGradient(colors:[.indigo,.purple,.pink],startPoint:.leading,endPoint:.trailing),in:Capsule())
                }.disabled(!browser.ready)
                Button { browser.refreshPicks() } label: {
                    Group {
                        if browser.discovery.fetching { ProgressView() }
                        else { Image(systemName:"arrow.clockwise") }
                    }.frame(width:46,height:46).background(.white.opacity(0.13),in:Circle())
                }.disabled(browser.discovery.fetching || !browser.ready).accessibilityLabel("Refresh suggestions")
                Menu {
                    Button("Start a fresh mix",systemImage:"shuffle") { browser.startRadio() }
                    Button("Reset dislikes and blocked artists",systemImage:"arrow.uturn.backward") {
                        browser.discovery.taste.blocked.removeAll()
                        browser.discovery.taste.dismissed.removeAll()
                        browser.discovery.persist()
                        browser.rankSongs()
                    }
                } label: { Image(systemName:"ellipsis").frame(width:32,height:44) }.accessibilityLabel("Radio options")
            }
            Text(browser.discovery.note.isEmpty ? "Unheard in U_player · Based on your listening" : browser.discovery.note)
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal,20).padding(.bottom,24)
    }
}

struct DiscoveryShelves: View {
    @ObservedObject var browser:Browser
    var body: some View {
        let d = browser.discovery
        VStack(alignment:.leading,spacing:0) {
            shelf("Discover Weekly",d.weekly)
            shelf("Because You Listened To " + d.title,d.because)
            shelf("Artists You Might Like",d.artists)
            shelf("New Releases",d.releases)
            shelf("Hidden Gems",d.gems)
            shelf("Explore More",d.explore)
        }
    }
    @ViewBuilder private func shelf(_ title:String,_ songs:[Browser.Song]) -> some View {
        if !songs.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                Text(title).font(.headline).lineLimit(2).padding(.horizontal,20)
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.top,spacing:12) {
                        ForEach(songs) { song in
                            Button {
                                browser.stopRadio()
                                browser.discovery.radio = true
                                browser.discovery.count = 0
                                browser.autoplay = true
                                browser.queue = [song]
                                browser.play(0)
                                browser.expanded = true
                            } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    CachedCover(url:URL(string:song.artwork)) { phase in
                                        if let image = phase.image { image.resizable().scaledToFill() }
                                        else { Color.gray.opacity(0.16) }
                                    }.frame(width:144,height:144).clipShape(RoundedRectangle(cornerRadius:10))
                                    Text(song.title).font(.subheadline)
                                    Text(song.artist).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).frame(width:144,alignment:.leading)
                            }.contextMenu {
                                Button("Add to playlist") { browser.playlists(song) }
                                FeedbackButtons(browser:browser,song:song)
                            }
                        }
                    }.padding(.horizontal,20)
                }
            }.padding(.bottom,28)
        }
    }
}

// Public Mix metadata only. No account tokens or playback requests.
enum YouTubeMix {
    private static let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 10
        return URLSession(configuration:config)
    }()

    static func fetch(_ id:String) async -> [Browser.Song] {
        guard id.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil,
              let url = URL(string:"https://www.youtube.com/watch?v=\(id)&list=RD\(id)&start_radio=1&hl=en"),
              let (data,response) = try? await session.data(from:url),
              (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled else { return [] }
        return parse(data,seed:id)
    }

    static func parse(_ data:Data,seed:String) -> [Browser.Song] {
        typealias Object = [String:Any]
        guard let start = data.range(of:Data("ytInitialData = ".utf8))?.upperBound,
              let end = data.range(of:Data(";</script>".utf8),in:start..<data.endIndex)?.lowerBound,
              let root = try? JSONSerialization.jsonObject(with:data[start..<end]) as? Object,
              let contents = root["contents"] as? Object,
              let page = (contents["twoColumnWatchNextResults"] ?? contents["singleColumnWatchNextResults"]) as? Object,
              let wrapper = page["playlist"] as? Object,
              let playlist = wrapper["playlist"] as? Object,
              let entries = playlist["contents"] as? [Object] else { return [] }
        func text(_ field:Any?) -> String? {
            guard let field = field as? Object else { return nil }
            return field["simpleText"] as? String ?? (field["runs"] as? [Object])?.compactMap { $0["text"] as? String }.joined()
        }
        var seen:Set<String> = [seed]
        return entries.compactMap { row -> Browser.Song? in
            guard let video = row["playlistPanelVideoRenderer"] as? Object,
                  let id = video["videoId"] as? String, id.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil,
                  seen.insert(id).inserted, let title = text(video["title"]),
                  let artist = text(video["shortBylineText"] ?? video["longBylineText"]) else { return nil }
            let parts = text(video["lengthText"])?.split(separator:":").compactMap { Int($0) } ?? []
            let duration = (2...3).contains(parts.count) && parts.allSatisfy({ (0..<100).contains($0) })
                ? parts.reduce(0) { $0*60+$1 } : nil
            return Browser.Song(id:id,title:title,artist:artist,lengthSeconds:duration)
        }
    }
}
