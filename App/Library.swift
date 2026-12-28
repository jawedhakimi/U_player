import SwiftUI
import UniformTypeIdentifiers

struct LocalPlaylist: Codable, Identifiable {
    var id = UUID()
    var name: String
    var songs: [Browser.Song] = []
    var source: YouTubeSource?

    mutating func add(_ song: Browser.Song) {
        guard !songs.contains(song) else { return }
        songs.append(song)
        source?.local.insert(song.id)
        source?.hidden.remove(song.id)
    }

    mutating func remove(_ offsets:IndexSet) {
        for i in offsets {
            source?.hidden.insert(songs[i].id)
            source?.local.remove(songs[i].id)
        }
        for i in offsets.sorted(by:>) { songs.remove(at:i) }
    }

    mutating func merge(_ incoming:YouTubeSource, tracks:[Browser.Song]) {
        var link = source ?? incoming
        guard link.id == incoming.id, link.channel == incoming.channel else { return }
        if name == link.title { name = incoming.title }
        link.title = incoming.title
        link.synced = Date()
        link.remoteOrder = tracks.map(\.id)
        var ids = Set<String>()
        let remote = tracks.filter { !link.hidden.contains($0.id) && ids.insert($0.id).inserted }
        let byID = Dictionary(uniqueKeysWithValues:remote.map { ($0.id,$0) })
        if link.customOrder {
            let existing = Set(songs.map(\.id))
            songs = songs.compactMap { byID[$0.id] ?? (link.local.contains($0.id) ? $0 : nil) }
                + remote.filter { !existing.contains($0.id) }
        } else {
            songs = remote + songs.filter { link.local.contains($0.id) && !ids.contains($0.id) }
        }
        source = link
    }

    var csv: String {
        func field(_ value:String) -> String {
            var clean = value.components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespaces)
            if let first = clean.first, "=+-@".contains(first) { clean = "'" + clean }
            return "\"" + clean.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        let rows = songs.map { song in
            [song.title,song.artist,song.id,"https://music.youtube.com/watch?v=" + song.id]
                .map(field).joined(separator:",")
        }
        return (["title,artist,youtube_video_id,youtube_url"] + rows).joined(separator:"\r\n") + "\r\n"
    }
}

struct YouTubeSource: Codable, Identifiable {
    let id: String
    let channel: String
    var title: String
    var synced: Date?
    var local = Set<String>()
    var hidden = Set<String>()
    var customOrder = false
    var remoteOrder: [String]?
}

struct PlaylistEdit: Identifiable, Equatable {
    let listID: UUID
    let playlist, channel, name, video, title: String
    let itemIDs: [String]
    var id: String { listID.uuidString + ":" + video }
    var adding: Bool { itemIDs.isEmpty }

    static func pending(_ list: LocalPlaylist, rows: [(item:String, video:String, title:String)]) -> [Self] {
        guard let link = list.source else { return [] }
        let remote = Dictionary(grouping: rows, by: { $0.video })
        func edit(_ video:String, _ title:String, _ ids:[String]) -> Self {
            Self(listID:list.id, playlist:link.id, channel:link.channel, name:link.title,
                 video:video, title:title, itemIDs:ids.sorted())
        }
        let additions = list.songs.compactMap { song -> Self? in
            guard link.local.contains(song.id), remote[song.id] == nil, !song.localOnly,
                  song.id.range(of:#"^[a-zA-Z0-9_-]{11}$"#,options:.regularExpression) != nil else { return nil }
            return edit(song.id,song.title,[])
        }
        return additions + link.hidden.sorted().compactMap { video in
            guard let matches = remote[video], let first = matches.first else { return nil }
            return edit(video,first.title,matches.map { $0.item })
        }
    }
}

struct SongCache: Codable {
    struct Entry: Codable {
        let query: String
        let songs: [Browser.Song]
    }
    private var entries: [Entry] = []
    mutating func save(_ songs: [Browser.Song], for query: String) {
        guard !songs.isEmpty else { return }
        entries.removeAll { $0.query == query.lowercased() }
        entries.insert(Entry(query:query.lowercased(),songs:Array(songs.prefix(40))),at:0)
        entries = Array(entries.prefix(20))
    }
    var songs: [Browser.Song] { entries.flatMap(\.songs) }
    func lookup(_ query: String) -> [Browser.Song] {
        entries.first { $0.query == query.lowercased() }?.songs ?? []
    }
}

struct ListeningHistory: Codable {
    struct Play: Identifiable, Codable {
        var id = UUID()
        let song: Browser.Song
        var date = Date()
        var seconds: Double?
        var skipped: Bool?
        var completed: Bool?
    }
    private(set) var plays: [Play] = []

    mutating func record(_ song: Browser.Song) {
        plays.insert(Play(song:song),at:0)
        if plays.count > 500 { plays.removeLast(plays.count - 500) }
    }

    mutating func feedback(seconds:Double, skipped:Bool, completed:Bool) {
        guard !plays.isEmpty else { return }
        plays[0].seconds = seconds
        plays[0].skipped = skipped
        plays[0].completed = completed
    }

    func recommendations(for song:Browser.Song, queue:[Browser.Song], related:[Browser.Song],
                         saved:[Browser.Song], cached:[Browser.Song], recent:[Browser.Song],
                         favorites:Set<String>, neighbors:Set<String> = [], limit:Int = 8, savedIDsOverride:Set<String>? = nil) -> [Browser.Song] {
        typealias Song = Browser.Song
        func artist(_ song:Song) -> String {
            let name = song.artist.lowercased().replacingOccurrences(of:" - topic",with:"")
                .replacingOccurrences(of:"vevo",with:"").trimmingCharacters(in:.whitespaces)
            return name == "youtube" ? "" : name
        }
        let ignored: Set<String> = ["official","music","video","audio","lyrics","feat","the","and","song","full","live","hd","remastered"]
        func words(_ song:Song) -> Set<String> {
            Set(song.title.lowercased().split { !$0.isLetter }.map(String.init)
                .filter { $0.count > 2 && !ignored.contains($0) })
        }

        // Older plays contribute less. Legacy history has no duration or skip data.
        var taste = [String:Double]()
        var affinity = [String:Double]()
        var follows = [String:Double]()
        for (i,play) in plays.prefix(150).enumerated() {
            let weight = 1.0 / (1 + Double(i)/30)
            let early = play.skipped == true && (play.seconds ?? 0) < 15
            let positive = play.completed == true || (play.seconds ?? 0) >= 30
            let signal = (early ? -5.0 : positive ? 3.0 : 0.3) * weight
            let name = artist(play.song)
            if !name.isEmpty { taste[name,default:0] += signal }
            affinity[play.song.id,default:0] += signal
            if i+1 < plays.count, plays[i+1].song == song, positive,
               play.date.timeIntervalSince(plays[i+1].date) < 1800 {
                follows[play.song.id,default:0] += 9 * weight
            }
        }
        let last = Set((plays.prefix(10).map(\.song) + recent).prefix(10).map(\.id))
        let savedIDs = savedIDsOverride ?? Set(saved.map(\.id))
        let seed = words(song)
        let singer = artist(song)
        var seen = Set(queue.map(\.id))
        seen.insert(song.id)
        var ranked: [(song:Song,artist:String,score:Double)] = []
        let pool = related + saved + cached + recent
        for (i,candidate) in pool.enumerated() {
            guard seen.insert(candidate.id).inserted else { continue }
            let name = artist(candidate)
            let tokens = words(candidate)
            if !singer.isEmpty && name == singer && seed.count >= 2 && tokens == seed { continue }
            var score = i < related.count ? 12 + 6/(1 + Double(i)/4) : 0
            if !name.isEmpty {
                if name == singer { score += 12 }
                score += min(10,max(-10,taste[name,default:0]))
            }
            score += min(10,Double(seed.intersection(tokens).count)*4)
            score += min(7,max(-24,affinity[candidate.id,default:0]))
            score += min(15,follows[candidate.id,default:0])
            if neighbors.contains(candidate.id) { score += 9 }
            if savedIDs.contains(candidate.id) { score += 4 }
            if favorites.contains(candidate.url.absoluteString) { score += 8 }
            if last.contains(candidate.id) { score -= 23 }
            ranked.append((candidate,name,score))
        }

        // Rerank after each pick so one channel cannot crowd out the whole mix.
        var picks = [Song]()
        var counts = [String:Int]()
        while picks.count < limit && !ranked.isEmpty {
            var best = 0
            var bestScore = -Double.infinity
            for i in ranked.indices {
                let item = ranked[i]
                let penalty = item.artist.isEmpty ? 0 : Double(counts[item.artist,default:0]) * 15
                if item.score - penalty > bestScore {
                    best = i
                    bestScore = item.score - penalty
                }
            }
            let chosen = ranked.remove(at:best)
            picks.append(chosen.song)
            counts[chosen.artist,default:0] += 1
        }
        return picks
    }
}

@MainActor
final class LocalLibrary: ObservableObject {
    private let file: URL
    private(set) var loadFailed = false
    @Published var lists: [LocalPlaylist] = [] {
        didSet {
            guard !loadFailed else { return }
            do {
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                try JSONEncoder().encode(lists).write(to:file,options:.atomic)
                failure = ""
            } catch { failure = "Could not save your playlists. " + error.localizedDescription }
        }
    }
    @Published var failure = ""
    init(file:URL = URL.applicationSupportDirectory.appending(path:"playlists.json")) {
        self.file = file
        do { lists = try JSONDecoder().decode([LocalPlaylist].self,from:Data(contentsOf:file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        catch {
            loadFailed = true
            failure = "Could not open your playlists. Saving is disabled to protect the existing file. " + error.localizedDescription
        }
    }
}

struct LibrarySheet: View {
    @ObservedObject var browser: Browser
    @ObservedObject var library: LocalLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creating = false
    @State private var deleting: LocalPlaylist?
    @State private var renaming: UUID?
    private var song: Browser.Song? { browser.adding }
    var body: some View {
        NavigationStack(path:$browser.playlistPath) {
            List {
                Button {
                    name = ""
                    renaming = nil
                    creating = true
                } label: { Label("New playlist",systemImage:"plus.circle.fill") }.disabled(library.loadFailed)
                if !library.failure.isEmpty { Text(library.failure).foregroundStyle(.red) }
                if library.lists.isEmpty {
                    Text("Save songs from search or Now Playing. Playlists stay on this iPhone. Streaming needs an internet connection.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(library.lists) { list in
                    if let song {
                        let saved = list.songs.contains(song)
                        Button {
                            if let i = library.lists.firstIndex(where:{$0.id == list.id}) {
                                library.lists[i].add(song)
                                dismiss()
                            }
                        } label: { Label(list.name,systemImage:saved ? "checkmark.circle" : "plus.circle").frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle()) }
                        .disabled(saved)
                    } else {
                        NavigationLink(value:list.id) {
                            HStack {
                                Image(systemName:list.source == nil ? "music.note.list" : "arrow.down.circle.fill").foregroundStyle(.pink)
                                Text(list.name)
                                Spacer()
                                Text(String(list.songs.count)).foregroundStyle(.secondary)
                            }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                        }
                        .swipeActions {
                            Button("Delete",role:.destructive) { deleting=list }
                            Button("Rename") { name=list.name; renaming=list.id; creating=true }.tint(.indigo)
                        }
                    }
                }
            }
            .navigationDestination(for:UUID.self) { id in
                PlaylistDetail(browser:browser,library:library,id:id)
            }
            .navigationTitle(song == nil ? "Playlists" : "Add to playlist")
            .toolbar { Button("Done") { dismiss() } }
            .alert(renaming == nil ? "New playlist" : "Rename playlist",isPresented:$creating) {
                TextField("Playlist name",text:$name)
                Button("Cancel",role:.cancel) {}
                Button("Save") {
                    let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
                    if let i = library.lists.firstIndex(where:{$0.id == renaming}) {
                        library.lists[i].name = clean
                    } else {
                        library.lists.append(LocalPlaylist(name:clean,songs:song.map { [$0] } ?? []))
                        if song != nil { dismiss() }
                    }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            .confirmationDialog("Delete this playlist?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting=nil }}),titleVisibility:.visible) {
                Button("Delete playlist",role:.destructive) { library.lists.removeAll { $0.id == deleting?.id } }
            }
        }.preferredColorScheme(.dark)
    }
}

struct PlaylistDetail: View {
    @ObservedObject var browser: Browser
    @ObservedObject var library: LocalLibrary
    let id: UUID
    @State private var exporting = false
    @State private var exportError = ""
    var body: some View {
        if let i = library.lists.firstIndex(where:{$0.id == id}) {
            let list = library.lists[i]
            List {
                if let date = list.source?.synced {
                    Label("YouTube · " + date.formatted(date:.abbreviated,time:.shortened),systemImage:"arrow.down.circle")
                        .foregroundStyle(.secondary).font(.caption)
                }
                if !list.songs.isEmpty {
                    Button { exporting=true } label: { Label("Export CSV",systemImage:"square.and.arrow.up") }
                }
                if !exportError.isEmpty { Text(exportError).foregroundStyle(.red) }
                if list.songs.isEmpty {
                    Text("Use the menu beside a search result to add songs.").foregroundStyle(.secondary)
                } else {
                    DownloadAction(store:browser.downloads,songs:list.songs,playlist:true)
                    Button { start(list,0) } label: { Label("Play all",systemImage:"play.fill") }
                }
                ForEach(list.songs) { song in
                    HStack {
                        Button { start(list,list.songs.firstIndex(of:song) ?? 0) } label: { SongRow(song:song) }.buttonStyle(.plain)
                        Menu {
                            ForEach(library.lists.filter { $0.id != list.id }) { destination in
                                Button(destination.name) {
                                    if let target = library.lists.firstIndex(where:{$0.id == destination.id}) {
                                        library.lists[target].add(song)
                                    }
                                }.disabled(destination.songs.contains(song))
                            }
                            Button("Add to queue") { browser.enqueue(song,next:false) }
                        } label: {
                            Image(systemName:"text.badge.plus").frame(width:32,height:40)
                        }.accessibilityLabel("Add to another playlist")
                    }
                }
                .onDelete { library.lists[i].remove($0) }
                .onMove { library.lists[i].songs.move(fromOffsets:$0,toOffset:$1); library.lists[i].source?.customOrder = true }
            }.navigationTitle(list.name).toolbar { EditButton() }
            .fileExporter(isPresented:$exporting,document:PlaylistCSV(list),contentType:.commaSeparatedText,
                          defaultFilename:list.name.replacingOccurrences(of:"/",with:"-")) { result in
                if case .failure(let error) = result { exportError = error.localizedDescription }
                else { exportError = "" }
            }
        }
    }
    func start(_ list: LocalPlaylist, _ offset: Int) {
        browser.stopRadio()
        browser.queue = list.songs
        browser.play(offset)
        browser.showLibrary = false
        browser.expanded = true
    }
}

struct CachedCover<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var loaded: URL?
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image, loaded == url { content(.success(Image(uiImage:image))) }
            else { content(.empty) }
        }.task(id:url) {
            guard let url, url.scheme == "https" else { return }
            if let cached = CoverStorage.images.object(forKey:url as NSURL) {
                image = cached
                loaded = url
                return
            }
            let request = URLRequest(url:url,cachePolicy:.returnCacheDataElseLoad,timeoutInterval:12)
            guard let (data,reply) = try? await CoverStorage.session.data(for:request),
                  (reply as? HTTPURLResponse)?.statusCode == 200,
                  !Task.isCancelled, let cover = UIImage(data:data) else { return }
            CoverStorage.images.setObject(cover,forKey:url as NSURL,cost:Int(cover.size.width * cover.size.height * 4))
            image = cover
            loaded = url
        }
    }
}

enum CoverStorage {
    static let images: NSCache<NSURL,UIImage> = {
        let cache = NSCache<NSURL,UIImage>()
        cache.totalCostLimit = 20 * 1024 * 1024
        cache.countLimit = 80
        return cache
    }()
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity:8_000_000,diskCapacity:64_000_000,diskPath:"UPlayerCovers")
        return URLSession(configuration:config)
    }()
}
