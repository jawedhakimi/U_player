import SwiftUI
import WebKit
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
              url.user == nil, url.password == nil,
              !["youtube.com","youtu.be","googlevideo.com"].contains(where:{ host.lowercased() == $0 || host.lowercased().hasSuffix("."+$0) }),
              url.pathExtension.isEmpty || formats.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }
    static func audioExtension(_ response:URLResponse, link:URL) -> String? {
        let types = ["audio/mpeg":"mp3","audio/mp4":"m4a","audio/x-m4a":"m4a","audio/aac":"aac",
                     "audio/wav":"wav","audio/x-wav":"wav","audio/flac":"flac","audio/x-flac":"flac",
                     "audio/aiff":"aiff","audio/x-aiff":"aiff","audio/x-caf":"caf"]
        if let type = response.mimeType?.lowercased() {
            if type.hasPrefix("text/") || type.hasPrefix("video/") { return nil }
            if let ext = types[type] { return ext }
        }
        let suggested = ((response.suggestedFilename ?? "") as NSString).pathExtension
        return [suggested,response.url?.pathExtension ?? "",link.pathExtension]
            .map { $0.lowercased() }.first { formats.contains($0) }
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
    @Published private(set) var savedIDs = Set<String>()
    func refreshFiles() {
        let ids = Set(available.map(\.id))
        if ids != savedIDs { savedIDs = ids }
    }
    @Published var automaticLikes = UserDefaults.standard.bool(forKey:"offlineLikes") {
        didSet { UserDefaults.standard.set(automaticLikes,forKey:"offlineLikes") }
    }
    @Published var lists = Set(UserDefaults.standard.stringArray(forKey:"offlineLists") ?? []) {
        didSet { UserDefaults.standard.set(Array(lists),forKey:"offlineLists") }
    }
    @Published var message = ""
    @Published var pending = Set<String>()
    var resolve: ((Browser.Song) async throws -> URL?)?
    @Published private(set) var unavailable = Set<String>()
    @Published private(set) var failures = [String:String]()

    func download(_ songs:[Browser.Song]) {
        guard !readOnly else { return }
        for song in songs where file(song) == nil {
            let item = entries.first { $0.id == song.id } ?? AudioSource(song:song)
            if let index = jobs.firstIndex(where:{ $0.0.id == song.id }) {
                jobs[index].1 = false
            } else { enqueue(item) }
        }
    }

    private var jobs:[(AudioSource,Bool)] = []
    private var running = false
    private(set) var readOnly = false
    private let session = URLSession(configuration:.ephemeral)
    var transfer: ((URLRequest) async throws -> (URL,URLResponse))?

    init() {
        do {
            try FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true)
            try FileManager.default.createDirectory(at:index.deletingLastPathComponent(),withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:index.path) {
                entries = try JSONDecoder().decode([AudioSource].self,from:Data(contentsOf:index))
                refreshFiles()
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
            savedIDs.remove(song.id)
            unavailable.remove(song.id)
            failures[song.id] = nil
            message = "Link saved."
            if now { enqueue(item) }
        } catch { message = error.localizedDescription }
    }

    func remove(_ item:AudioSource) {
        guard !pending.contains(item.id) else { return }
        do {
            if let url = item.file(in:Self.folder) { try FileManager.default.removeItem(at:url) }
            try commit(entries.filter { $0.id != item.id })
            savedIDs.remove(item.id)
            failures[item.id] = nil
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
        guard (item.link != nil || (!automatic && !item.song.localOnly)), item.file(in:Self.folder) == nil, !readOnly, pending.insert(item.id).inserted else { return }
        unavailable.remove(item.id)
        failures[item.id] = nil
        jobs.append((item,automatic))
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            while !jobs.isEmpty {
                let (entry,auto) = jobs.removeFirst()
                defer { pending.remove(entry.id) }
                var source = entry.link.flatMap { AudioSource.direct($0.absoluteString) }
                if source == nil && !auto {
                    do { source = try await resolve?(entry.song) }
                    catch {
                        failures[entry.id] = "Couldn’t check the audio source. " + error.localizedDescription
                        message = entry.song.title + " · " + (failures[entry.id] ?? "")
                        continue
                    }
                }
                guard let link = source else {
                    unavailable.insert(entry.id)
                    failures[entry.id] = "This source has no compatible audio file to save. You can attach your own copy."
                    message = entry.song.title + " · " + (failures[entry.id] ?? "")
                    continue
                }
                var request = URLRequest(url:link)
                request.allowsExpensiveNetworkAccess = !auto
                request.allowsConstrainedNetworkAccess = !auto
                request.allowsCellularAccess = !auto
                do {
                    let temporary:URL
                    let response:URLResponse
                    if let transfer { (temporary,response) = try await transfer(request) }
                    else { (temporary,response) = try await session.download(for:request) }
                    defer { try? FileManager.default.removeItem(at:temporary) }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          http.url?.scheme == "https" else { throw URLError(.badServerResponse) }
                    guard let ext = AudioSource.audioExtension(response,link:link) else {
                        failures[entry.id] = "The response was not a supported audio file."
                        message = "This link didn’t return an audio file. Use a direct audio URL or import from Files."
                        continue
                    }
                    try await save(entry,from:temporary,ext:ext)
                } catch { failures[entry.id] = error.localizedDescription; message = "Couldn’t download \(entry.song.title). \(error.localizedDescription)" }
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
        failures[item.id] = nil
        unavailable.remove(item.id)
        savedIDs.insert(item.id)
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
    @State private var available:[AudioSource] = []
    @State private var linked:[AudioSource] = []
    private func refresh(_ entries:[AudioSource]) {
        available = entries.filter { store.savedIDs.contains($0.id) }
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
    @ViewBuilder private var playbackRows:some View {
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
        if let song = browser.selected {
            DownloadAction(store:store,songs:[song],playlist:false)
        }
        if !library.lists.isEmpty {
            Section("Download playlists") {
                ForEach(library.lists) { list in
                    if !list.songs.isEmpty {
                        DownloadAction(store:store,songs:list.songs,playlist:true,name:list.name)
                    }
                }
            }
        }
        if !store.message.isEmpty { Text(store.message).font(.footnote) }
        if !store.pending.isEmpty { ProgressView("Saving \(store.pending.count) tracks…") }
    }

    @ViewBuilder private var savedRows:some View {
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
    }

    @ViewBuilder private var importRows:some View {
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
                if !link.isEmpty && AudioSource.direct(link) == nil {
                    Text("Enter a direct HTTPS audio link. YouTube pages can’t be saved here.").font(.footnote)
                }
                Button("Download now",systemImage:"arrow.down.circle") { register(now:true) }.disabled(AudioSource.direct(link)==nil)
                if target != nil { Button("Save link for automatic download") { register(now:false) }.disabled(AudioSource.direct(link)==nil) }
            }
        } header: { Text("Add audio") } footer: {
            Text("Choose a song to attach a file or link. Use audio you have permission to save, such as MP3, M4A, FLAC or WAV. YouTube pages and streaming links aren’t downloadable files.")
        }.disabled(store.readOnly)
    }

    @ViewBuilder private var linkedRows:some View {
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

    var body:some View {
        NavigationStack {
            List {
                playbackRows
                savedRows
                importRows
                linkedRows
            }
            .navigationTitle("Downloads")
            .onChange(of:store.savedIDs) { _,_ in refresh(store.entries) }
            .onChange(of:store.entries.map(\.id)) { _,_ in refresh(store.entries) }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                refresh(store.entries)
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

struct DownloadAction:View {
    @ObservedObject var store:Downloads
    let songs:[Browser.Song]
    let playlist:Bool
    var name:String? = nil
    @State private var details = false
    @State private var recovery:[Browser.Song] = []
    var body:some View {
        let ids = Set(songs.map(\.id))
        let count = ids.count
        let waiting = ids.intersection(store.pending).count
        let failed = ids.lazy.filter { store.failures[$0] != nil }.count
        let saved = ids.intersection(store.savedIDs).count
        let title = name.map { "Download " + $0 } ?? (playlist ? "Download playlist":"Download this song")
        Button {
            if failed > 0 { recovery = songs.filter { store.failures[$0.id] != nil }; details = true; store.download(songs.filter { store.failures[$0.id] == nil }) }
            else { store.download(songs) }
        } label: {
            if waiting > 0 {
                Label(playlist ? "Downloading · \(saved)/\(count)" : "Downloading…",systemImage:"arrow.down.circle")
            } else if failed > 0 {
                Label(playlist ? "\(failed) unavailable · Details" : (ids.isDisjoint(with:store.unavailable) ? "Download failed · Details" : "Add audio file"),systemImage:"exclamationmark.circle")
            } else if saved == count {
                Label(name.map { $0 + " · Downloaded" } ?? "Downloaded",systemImage:"checkmark.circle.fill")
            } else { Label(title,systemImage:"arrow.down.circle") }
        }
        .disabled(waiting > 0 || count == 0 || saved == count || store.readOnly)
        .sheet(isPresented:$details) {
            DownloadRecovery(store:store,songs:recovery)
        }
    }
}

private struct DownloadRecovery:View {
    @ObservedObject var store:Downloads
    let songs:[Browser.Song]
    @Environment(\.dismiss) private var dismiss
    @State private var target:Browser.Song?
    @State private var importing = false
    @State private var link = ""
    @State private var importError = ""
    var body:some View {
        NavigationStack {
            List {
                ForEach(Array(songs.enumerated()),id:\.offset) { _,song in
                    if let reason = store.failures[song.id] {
                        Section {
                            Text(reason).foregroundStyle(.secondary)
                            if !store.unavailable.contains(song.id) {
                                Button("Retry download") { store.download([song]) }
                            }
                            Button("Import from Files",systemImage:"folder") {
                                target = song
                                importing = true
                            }
                            Button("Add direct audio link",systemImage:"link") {
                                target = song
                                link = ""
                            }
                            if target == song && !importing {
                                TextField("Direct HTTPS audio URL",text:$link)
                                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button("Download now") {
                                    if let url = AudioSource.direct(link) {
                                        store.register(song,link:url,now:true)
                                        link = ""
                                    }
                                }.disabled(AudioSource.direct(link) == nil)
                            }
                        } header: { Text(song.title).textCase(nil) }
                    } else if store.pending.contains(song.id) {
                        ProgressView(song.title)
                    } else if store.savedIDs.contains(song.id) {
                        Label(song.title,systemImage:"checkmark.circle")
                    }
                }
                if !importError.isEmpty { Text(importError) }
                Text("Use audio you have permission to save. A YouTube page link is not an audio file.").font(.footnote)
            }
            .navigationTitle("Offline audio")
            .toolbar { Button("Done") { dismiss() } }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.audio]) { result in
                guard let target else { return }
                switch result {
                case .success(let url):
                    Task {
                        await store.importFile(url,song:target)
                        importError = store.savedIDs.contains(target.id) ? "" : store.message
                    }
                case .failure(let error): importError = error.localizedDescription
                }
            }
        }
    }
}

@MainActor
final class AudioDownloadResolver {
    // Use only an already supplied, unencrypted audio file matching this song.
    // Keep temporary media URLs out of the persistent download index.
    private lazy var page:WKWebView = {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame:.zero,configuration:config)
        view.setAllMediaPlaybackSuspended(true,completionHandler:nil)
        return view
    }()

    private enum Lookup { case waiting, unavailable, found(URL) }

    private func direct(_ song:Browser.Song, in view:WKWebView) async -> Lookup {
        guard view.url?.host == "m.youtube.com" else { return .waiting }
        let script = """
        if (location.origin !== "https://m.youtube.com" || new URL(location.href).searchParams.get("v") !== key) return null;
        const initial = window.ytInitialPlayerResponse;
        const active = document.querySelector("#movie_player")?.getPlayerResponse?.();
        let complete = false;
        for (const data of [initial,active]) {
          if (data?.videoDetails?.videoId !== key || data.videoDetails.isLiveContent ||
              data.playabilityStatus?.status !== "OK") continue;
          if (data.streamingData?.adaptiveFormats?.length) complete = true;
          const file = data.streamingData?.adaptiveFormats?.find(f =>
            f.mimeType?.startsWith("audio/mp4") && !f.drmFamilies && !f.signatureCipher && !f.cipher && f.url);
          if (file) return file.url;
        }
        return complete ? "unavailable" : null;
        """
        return await withCheckedContinuation { continuation in
            view.callAsyncJavaScript(script,arguments:["key":song.id],in:nil,in:.page) { result in
                let value = (try? result.get()) as? String
                if value == "unavailable" { continuation.resume(returning:.unavailable); return }
                guard let raw = value, let url = URL(string:raw),
                      url.scheme == "https", url.host?.hasSuffix(".googlevideo.com") == true,
                      url.path == "/videoplayback", url.user == nil, url.password == nil else {
                    continuation.resume(returning:.waiting)
                    return
                }
                continuation.resume(returning:.found(url))
            }
        }
    }

    func audio(for song:Browser.Song,current:WKWebView?) async throws -> URL? {
        guard song.id.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil else { return nil }
        if let current, case .found(let url) = await direct(song,in:current) { return url }
        page.load(URLRequest(url:song.url))
        defer { page.stopLoading() }
        var misses = 0
        for _ in 0..<20 {
            try await Task.sleep(for:.milliseconds(350))
            switch await direct(song,in:page) {
            case .found(let url): return url
            case .unavailable:
                misses += 1
                if misses >= 3 && !page.isLoading { return nil }
            case .waiting: misses = 0
            }
        }
        if misses > 0 { return nil }
        throw URLError(.timedOut)
    }
}
