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
    }
    private(set) var plays: [Play] = []

    mutating func record(_ song: Browser.Song) {
        plays.insert(Play(song:song),at:0)
        if plays.count > 500 { plays.removeLast(plays.count - 500) }
    }

    func recommendations(for song:Browser.Song, queue:[Browser.Song], related:[Browser.Song],
                         saved:[Browser.Song], cached:[Browser.Song], recent:[Browser.Song],
                         favorites:Set<String>) -> [Browser.Song] {
        typealias Song = Browser.Song
        func artist(_ song:Song) -> String {
            let name = song.artist.lowercased().replacingOccurrences(of:" - topic",with:"")
            return name == "youtube" ? "" : name
        }
        func words(_ song:Song) -> Set<String> {
            let ignored: Set<String> = ["official","music","video","audio","lyrics","feat","the","and","song","full","live"]
            return Set(song.title.lowercased().split { !$0.isLetter }.map(String.init)
                .filter { $0.count > 2 && !ignored.contains($0) })
        }
        let history = plays.prefix(100).map(\.song)
        let counts = Dictionary(grouping:history,by:artist).mapValues(\.count)
        let last = Set((history + recent).prefix(10).map(\.id))
        let relatedIDs = Set(related.map(\.id))
        let savedIDs = Set(saved.map(\.id))
        let seed = words(song)
        let singer = artist(song)
        var seen = Set(queue.map(\.id))
        seen.insert(song.id)
        var ranked: [(song:Song,score:Int)] = []
        for candidate in related + saved + cached + recent {
            guard seen.insert(candidate.id).inserted else { continue }
            let name = artist(candidate)
            var score = relatedIDs.contains(candidate.id) ? 12 : 0
            if !name.isEmpty {
                if name == singer { score += 12 }
                score += min(8,counts[name,default:0])
            }
            score += min(10,seed.intersection(words(candidate)).count * 4)
            if savedIDs.contains(candidate.id) { score += 4 }
            if favorites.contains(candidate.url.absoluteString) { score += 6 }
            if last.contains(candidate.id) { score -= 20 }
            ranked.append((candidate,score))
        }
        return ranked.sorted { $0.score > $1.score }.prefix(8).map(\.song)
    }
}

@MainActor
final class LocalLibrary: ObservableObject {
    private let file: URL
    @Published var lists: [LocalPlaylist] = [] {
        didSet {
            do {
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                try JSONEncoder().encode(lists).write(to:file,options:.atomic)
                failure = ""
            } catch { failure = "Could not save your playlists. " + error.localizedDescription }
        }
    }
    @Published var failure = ""
    init() {
        file = URL.applicationSupportDirectory.appending(path:"playlists.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        do { lists = try JSONDecoder().decode([LocalPlaylist].self,from:Data(contentsOf:file)) }
        catch { failure = "Could not open your playlists. " + error.localizedDescription }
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
        NavigationStack {
            List {
                Button {
                    name = ""
                    renaming = nil
                    creating = true
                } label: { Label("New playlist",systemImage:"plus.circle.fill") }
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
                        } label: { Label(list.name,systemImage:saved ? "checkmark.circle" : "plus.circle") }
                        .disabled(saved)
                    } else {
                        NavigationLink {
                            PlaylistDetail(browser:browser,library:library,id:list.id)
                        } label: {
                            HStack {
                                Image(systemName:list.source == nil ? "music.note.list" : "arrow.down.circle.fill").foregroundStyle(.pink)
                                Text(list.name)
                                Spacer()
                                Text(String(list.songs.count)).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Delete",role:.destructive) { deleting=list }
                            Button("Rename") { name=list.name; renaming=list.id; creating=true }.tint(.indigo)
                        }
                    }
                }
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
            guard let url else { return }
            let request = URLRequest(url:url,cachePolicy:.returnCacheDataElseLoad,timeoutInterval:12)
            guard let (data,reply) = try? await CoverStorage.session.data(for:request),
                  (reply as? HTTPURLResponse)?.statusCode == 200,
                  !Task.isCancelled, let cover = UIImage(data:data) else { return }
            image = cover
            loaded = url
        }
    }
}

enum CoverStorage {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity:8_000_000,diskCapacity:64_000_000,diskPath:"UPlayerCovers")
        return URLSession(configuration:config)
    }()
}
