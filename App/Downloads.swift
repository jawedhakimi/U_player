import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct AudioSource: Codable, Identifiable {
    var song: Browser.Song
    var link: URL?
    var filename: String?
    var id:String { song.id }

    static let formats = ["mp3","m4a","aac","wav","aiff","flac","caf"]
    static func direct(_ value:String) -> URL? {
        guard let url = URL(string:value.trimmingCharacters(in:.whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, formats.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }
    static func name(_ title:String,ext:String) -> String {
        let safe = title.components(separatedBy:CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        return String(safe.prefix(35)).trimmingCharacters(in:CharacterSet(charactersIn:". ")) + " - " + UUID().uuidString.prefix(8) + "." + ext
    }
    func file(in folder:URL) -> URL? {
        guard let filename, !filename.contains("/"), Self.formats.contains((filename as NSString).pathExtension) else { return nil }
        let url = folder.appendingPathComponent(filename)
        guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
        return url
    }
}

@MainActor
final class Downloads:ObservableObject {
    static let folder = URL.documentsDirectory.appending(path:"Music",directoryHint:.isDirectory)
    private let index = URL.applicationSupportDirectory.appending(path:"offline-library.json")
    @Published private(set) var entries:[AudioSource] = []
    @Published var automaticLikes = UserDefaults.standard.bool(forKey:"offlineLikes") {
        didSet { UserDefaults.standard.set(automaticLikes,forKey:"offlineLikes") }
    }
    @Published var lists = Set(UserDefaults.standard.stringArray(forKey:"offlineLists") ?? []) {
        didSet { UserDefaults.standard.set(Array(lists),forKey:"offlineLists") }
    }
    @Published var message = ""
    @Published var pending = Set<String>()
    private var jobs:[(AudioSource,Bool)] = []
    private var running = false
    private(set) var readOnly = false
    private let session = URLSession(configuration:.ephemeral)

    init() {
        do {
            try FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true)
            try FileManager.default.createDirectory(at:index.deletingLastPathComponent(),withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:index.path) {
                entries = try JSONDecoder().decode([AudioSource].self,from:Data(contentsOf:index))
            }
        } catch { readOnly = true; message = "Cannot open downloads. Your files have been left untouched." }
    }

    var available:[AudioSource] { entries.filter { $0.file(in:Self.folder) != nil } }
    func file(_ song:Browser.Song) -> URL? { entries.first { $0.id == song.id }?.file(in:Self.folder) }

    private func commit(_ updated:[AudioSource]) throws {
        guard !readOnly else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(updated).write(to:index,options:.atomic)
        entries = updated
    }

    func register(_ song:Browser.Song,link:URL,now:Bool) {
        guard file(song) == nil, !pending.contains(song.id) else { return }
        let item = AudioSource(song:song,link:link)
        do {
            try commit([item] + entries.filter { $0.id != song.id })
            message = "Link saved."
            if now { enqueue(item) }
        } catch { message = error.localizedDescription }
    }

    func remove(_ item:AudioSource) {
        guard !pending.contains(item.id) else { return }
        do {
            if let url = item.file(in:Self.folder) { try FileManager.default.removeItem(at:url) }
            try commit(entries.filter { $0.id != item.id })
            message = ""
        } catch { message = error.localizedDescription }
    }

    func sync(_ library:LocalLibrary,likes:Data) {
        let matches = eligible(library.lists,likes:likes)
        jobs.removeAll { item, automatic in
            guard automatic && !matches.contains(item.id) else { return false }
            pending.remove(item.id)
            return true
        }
        for item in entries where matches.contains(item.id) { enqueue(item,automatic:true) }
    }

    func eligible(_ playlists:[LocalPlaylist],likes:Data) -> Set<String> {
        guard automaticLikes || !lists.isEmpty else { return [] }
        let favorites = (try? JSONDecoder().decode(Set<String>.self,from:likes)) ?? []
        let ids = Set(playlists.filter { lists.contains($0.id.uuidString) }.flatMap { $0.songs.map(\.id) })
        return Set(entries.compactMap { item in
            guard item.link != nil else { return nil }
            let favorite = automaticLikes && favorites.contains(item.song.url.absoluteString)
            return ids.contains(item.id) || favorite ? item.id : nil
        })
    }

    func enqueue(_ item:AudioSource,automatic:Bool = false) {
        guard item.link != nil, item.file(in:Self.folder) == nil, !readOnly, pending.insert(item.id).inserted else { return }
        jobs.append((item,automatic))
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            while !jobs.isEmpty {
                let (entry,auto) = jobs.removeFirst()
                defer { pending.remove(entry.id) }
                guard let link = entry.link, AudioSource.direct(link.absoluteString) != nil else { continue }
                var request = URLRequest(url:link)
                request.allowsExpensiveNetworkAccess = !auto
                request.allowsConstrainedNetworkAccess = !auto
                request.allowsCellularAccess = !auto
                do {
                    let (temporary,response) = try await session.download(for:request)
                    defer { try? FileManager.default.removeItem(at:temporary) }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          http.url?.scheme == "https" else { throw URLError(.badServerResponse) }
                    try await save(entry,from:temporary,ext:link.pathExtension.lowercased())
                } catch { message = "Couldn’t download \(entry.song.title). \(error.localizedDescription)" }
            }
        }
    }

    func importFile(_ url:URL,song:Browser.Song) async {
        guard !readOnly, file(song) == nil, pending.insert(song.id).inserted else { return }
        defer { pending.remove(song.id) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { try await save(AudioSource(song:song),from:url,ext:url.pathExtension.lowercased()) }
        catch { message = "Couldn’t import the file. \(error.localizedDescription)" }
    }

    private func save(_ item:AudioSource,from source:URL,ext:String) async throws {
        guard AudioSource.formats.contains(ext) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let name = AudioSource.name(item.song.title,ext:ext)
        let destination = Self.folder.appendingPathComponent(name)
        let staging = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString+"."+ext)
        defer { try? FileManager.default.removeItem(at:staging) }
        try await Task.detached(priority:.utility) {
            let info = try source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            try FileManager.default.copyItem(at:source,to:staging)
            let asset = AVURLAsset(url:staging)
            guard try await asset.load(.isPlayable), try await !asset.load(.hasProtectedContent),
                  try await !asset.loadTracks(withMediaType:.audio).isEmpty,
                  try await asset.loadTracks(withMediaType:.video).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        }.value
        try FileManager.default.moveItem(at:staging,to:destination)
        var saved = item
        saved.filename = name
        do { try commit([saved] + entries.filter { $0.id != item.id }) }
        catch { try? FileManager.default.removeItem(at:destination); throw error }
        message = "Saved \(item.song.title) to Music."
    }
}

struct DownloadsView:View {
    @ObservedObject var browser:Browser
    @ObservedObject var store:Downloads
    @ObservedObject var library:LocalLibrary
    @AppStorage("likedTracks") private var likes = Data()
    @Environment(\.dismiss) private var dismiss
    @State private var target:Browser.Song?
    @State private var preview:Double?
    @Environment(\.scenePhase) private var phase
    @State private var available:[AudioSource] = []
    @State private var linked:[AudioSource] = []
    private func refresh(_ entries:[AudioSource]) {
        available = entries.filter { $0.file(in:Downloads.folder) != nil }
        let saved = Set(available.map(\.id))
        linked = entries.filter { $0.link != nil && !saved.contains($0.id) }
    }
    @State private var initialized = false
    private var favorites:Set<String> { (try? JSONDecoder().decode(Set<String>.self,from:likes)) ?? [] }
    @State private var link = ""
    @State private var importing = false
    @State private var deleting:AudioSource?
    @State private var importTarget:Browser.Song?

    private func local(_ title:String) -> Browser.Song {
        .init(id:"local-"+UUID().uuidString,title:title,artist:"On My iPhone")
    }
    private func register(now:Bool) {
        guard let url = AudioSource.direct(link) else { return }
        store.register(target ?? local(url.deletingPathExtension().lastPathComponent),link:url,now:now)
        link = ""
        target = nil
        store.sync(library,likes:likes)
    }
    var body:some View {
        NavigationStack {
            List {
                if browser.offlineQueue, let song = browser.selected {
                    Section("Now playing") {
                        Text(song.title).lineLimit(2)
                        SeekBar(position:browser.track.position,duration:browser.track.duration,preview:$preview) {
                            browser.control("seek",$0)
                        }
                        .onChange(of:song.id) { preview=nil }
                        HStack {
                            Button { browser.step(-1) } label: { Image(systemName:"backward.end.fill") }.disabled(browser.index<=0)
                            Spacer()
                            Button { browser.control("toggle") } label: { Image(systemName:browser.showPause ? "pause.fill":"play.fill") }
                            Spacer()
                            Button { browser.step(1) } label: { Image(systemName:"forward.end.fill") }.disabled(!browser.canAdvance)
                            Spacer()
                            Button { browser.stopDownloads() } label: { Image(systemName:"stop.fill") }.accessibilityLabel("Stop")
                        }.buttonStyle(.borderless).font(.title2)
                    }
                }
                if !store.message.isEmpty { Text(store.message).font(.footnote) }
                if !store.pending.isEmpty { ProgressView("Saving \(store.pending.count) tracks…") }
                Section("On My iPhone › U_player › Music") {
                    if available.isEmpty { Text("No audio files saved yet.").foregroundStyle(.secondary) }
                    ForEach(available) { item in
                        Button {
                            browser.stopRadio()
                            browser.offlineQueue = true
                            browser.queue = available.map(\.song)
                            browser.play(available.firstIndex { $0.id == item.id } ?? 0)
                        } label: {
                            Label(item.song.title,systemImage:browser.selected == item.song ? "waveform":"music.note")
                                .lineLimit(2).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.contextMenu {
                            if let url = item.file(in:Downloads.folder) { ShareLink(item:url) }
                            Button("Delete file",role:.destructive) { deleting=item }
                                .disabled(browser.selected == item.song)
                        }.swipeActions {
                            Button("Delete",role:.destructive) { deleting=item }.disabled(browser.selected == item.song)
                        }
                    }
                }
                Section {
                    Menu {
                        Button("New local song") { target=nil }
                        if let song = browser.selected, !song.localOnly { Button("Now playing · "+song.title) { target=song } }
                        ForEach(browser.recent.filter { favorites.contains($0.url.absoluteString) }) { song in
                            Button("★ "+song.title) { target=song }
                        }
                        ForEach(library.lists) { list in
                            Menu(list.name) {
                                ForEach(list.songs) { song in Button(song.title) { target=song } }
                            }
                        }
                    } label: {
                        Label(target?.title ?? "New local song",systemImage:"music.note.list").lineLimit(2)
                    }
                    if let target {
                        let key = target.url.absoluteString
                        let starred = favorites.contains(key)
                        Button(starred ? "Remove from U_player favorites" : "Add to U_player favorites",systemImage:starred ? "star.fill":"star") {
                            var updated = favorites
                            if starred { updated.remove(key) } else { updated.insert(key) }
                            likes = (try? JSONEncoder().encode(updated)) ?? likes
                        }
                    }
                    if let target, store.file(target) != nil { Text("Already saved").foregroundStyle(.secondary) }
                    else {
                        Button("Import from Files",systemImage:"folder") { importTarget=target; importing=true }
                        TextField("Direct HTTPS audio link",text:$link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Download now",systemImage:"arrow.down.circle") { register(now:true) }.disabled(AudioSource.direct(link)==nil)
                        if target != nil { Button("Save link for automatic download") { register(now:false) }.disabled(AudioSource.direct(link)==nil) }
                    }
                } header: { Text("Add audio") } footer: {
                    Text("Choose a song to attach a file or link. Use audio you have permission to save, such as MP3, M4A, FLAC or WAV. YouTube pages and streaming links aren’t downloadable files.")
                }.disabled(store.readOnly)
                if !linked.isEmpty {
                    Section("Linked songs") {
                        Button("Download all linked songs") { for item in linked { store.enqueue(item) } }
                        ForEach(linked) { item in
                            Button(item.song.title) { store.enqueue(item) }.disabled(store.pending.contains(item.id))
                                .swipeActions { Button("Forget",role:.destructive) { store.remove(item) } }
                        }
                    }
                }
                Section {
                    Toggle("U_player favorites",isOn:$store.automaticLikes)
                    ForEach(library.lists) { list in
                        let key = list.id.uuidString
                        Toggle(list.name,isOn:Binding(get:{store.lists.contains(key)},set:{ enabled in
                            if enabled { store.lists.insert(key) } else { store.lists.remove(key) }
                        }))
                    }
                } header: { Text("Automatic downloads") } footer: {
                    Text("Saves linked audio for selected U_player playlists and starred songs while the app is open on an unrestricted Wi-Fi connection. YouTube Music likes are separate.")
                }
                .onChange(of:store.lists) { _,_ in store.sync(library,likes:likes) }
                .onChange(of:store.automaticLikes) { _,_ in store.sync(library,likes:likes) }
            }
            .navigationTitle("Downloads")
            .onReceive(store.$entries) { refresh($0) }
            .onChange(of:phase) { _,state in if state == .active { refresh(store.entries) } }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                if let song = browser.selected, !song.localOnly { target=song }
            }
            .toolbar { Button("Done") { dismiss() } }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.audio]) { result in
                if case .success(let url) = result {
                    let song = importTarget ?? local(url.deletingPathExtension().lastPathComponent)
                    Task { await store.importFile(url,song:song) }
                    target=nil
                }
            }
            .confirmationDialog("Delete this file and its saved link?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting=nil } }),presenting:deleting) { item in
                Button("Delete",role:.destructive) {
                    guard browser.selected?.id != item.id else { return }
                    store.remove(item)
                    if browser.offlineQueue, store.file(item.song) == nil,
                       let offset = browser.queue.firstIndex(where:{ $0.id == item.id }) {
                        if offset < browser.index { browser.index -= 1 }
                        browser.queue.remove(at:offset)
                    }
                }
            }
        }
    }
}
