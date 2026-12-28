import SwiftUI
import Combine
import AuthenticationServices
import CryptoKit
import Security
import UniformTypeIdentifiers

struct PlaylistCSV: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let contents: Data
    init(_ list: LocalPlaylist) { contents = Data(list.csv.utf8) }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        contents = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:contents)
    }
}

private struct SyncError: LocalizedError {
    let errorDescription: String?
    init(_ message:String) { errorDescription = message }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
}

// YouTube Data API. OAuth credentials never enter either web player.
@MainActor
final class YouTubeSync: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let bundledClient = Bundle.main.object(forInfoDictionaryKey:"GIDClientID") as? String ?? ""
    @Published var clientID = UserDefaults.standard.string(forKey:"googleIOSClient") ?? YouTubeSync.bundledClient
    struct Account: Codable, Identifiable {
        let id, name, client: String
        let editing: Bool
    }
    @Published private(set) var profiles = (try? JSONDecoder().decode([Account].self,from:UserDefaults.standard.data(forKey:"youtubeProfiles") ?? Data())) ?? []
    @Published private(set) var activeID = UserDefaults.standard.string(forKey:"youtubeActive") ?? ""
    @Published var accountName = ""
    @Published private(set) var channels = Set<String>()
    @Published private(set) var ignored = Set(UserDefaults.standard.stringArray(forKey:"pausedPlaylists") ?? [])
    @Published var includeLikes = UserDefaults.standard.bool(forKey:"includeYouTubeLikes") {
        didSet { UserDefaults.standard.set(includeLikes,forKey:"includeYouTubeLikes") }
    }
    private func persistProfiles() {
        UserDefaults.standard.set(try? JSONEncoder().encode(profiles),forKey:"youtubeProfiles")
        UserDefaults.standard.set(activeID,forKey:"youtubeActive")
        UserDefaults.standard.set(clientID,forKey:"googleIOSClient")
        UserDefaults.standard.set(twoWay,forKey:"youtubeTwoWay")
    }
    func selectAccount(_ profile:Account?) {
        guard !busy else { return }
        activeID = profile?.id ?? UUID().uuidString
        clientID = profile?.client ?? (Self.bundledClient.isEmpty ? clientID : Self.bundledClient)
        twoWay = profile?.editing ?? false
        token = ""
        expires = .distantPast
        changes = []
        channels = []
        accountName = ""
        message = ""
        connected = profile != nil && refreshCredential() != nil
        UserDefaults.standard.removeObject(forKey:"youtubeLastRefresh")
        persistProfiles()
    }
    func setSync(_ id:String, enabled:Bool) {
        if enabled { ignored.remove(id) } else { ignored.insert(id) }
        changes.removeAll { $0.playlist == id }
        UserDefaults.standard.set(Array(ignored),forKey:"pausedPlaylists")
    }
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var progress = ""
    private var browserSession: ASWebAuthenticationSession?
    private var token = ""
    private var expires = Date.distantPast
    private let network = URLSession(configuration:.ephemeral)
    @Published var twoWay = UserDefaults.standard.bool(forKey:"youtubeTwoWay")
    @Published private(set) var changes: [PlaylistEdit] = []
    private var scope: String {
        "https://www.googleapis.com/auth/" + (twoWay ? "youtube.force-ssl" : "youtube.readonly")
    }

    private var key: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"UPlayer.Google.YouTube",
         kSecAttrAccount as String:activeID.isEmpty ? clientID : clientID + ":" + activeID]
    }
    private func refreshCredential() -> String? {
        var query = key
        query[kSecReturnData as String] = true
        var item:CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data:data,encoding:.utf8)
    }
    private func saveCredential(_ value:String) throws {
        let attributes: [String:Any] = [kSecValueData as String:Data(value.utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result = SecItemUpdate(key as CFDictionary,attributes as CFDictionary)
        if result == errSecSuccess { return }
        guard result == errSecItemNotFound,
              SecItemAdd(key.merging(attributes) { a,_ in a } as CFDictionary,nil) == errSecSuccess else {
            throw SyncError("Could not save your Google session in Keychain.")
        }
    }

    override init() {
        super.init()
        connected = !clientID.isEmpty && refreshCredential() != nil
        if connected && !profiles.contains(where:{$0.id == activeID}) {
            profiles.append(Account(id:activeID,name:"YouTube",client:clientID,editing:twoWay))
            persistProfiles()
        }
    }

    func presentationAnchor(for session:ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? UIWindow()
    }

    var validClientID: Bool {
        clientID.trimmingCharacters(in:.whitespacesAndNewlines).range(of:#"^[0-9]+-[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$"#,
                            options:.regularExpression) != nil
    }

    func login(_ library:LocalLibrary) {
        guard !busy else { return }
        clientID = clientID.trimmingCharacters(in:.whitespacesAndNewlines)
        guard validClientID else {
            message = "Enter the public iOS client ID ending in .apps.googleusercontent.com."
            return
        }
        let scheme = clientID.split(separator:".").reversed().joined(separator:".")
        let redirect = scheme + ":/oauth2redirect"
        let state = UUID().uuidString
        let verifier = SymmetricKey(size:.bits256).withUnsafeBytes { Data($0).base64URL }
        let challenge = Data(SHA256.hash(data:Data(verifier.utf8))).base64URL
        let args = ["client_id":clientID,"redirect_uri":redirect,"response_type":"code","scope":scope,
                    "state":state,"code_challenge":challenge,"code_challenge_method":"S256",
                    "prompt":"select_account consent","access_type":"offline"]
        var url = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = args.map { URLQueryItem(name:$0.key,value:$0.value) }
        busy = true
        progress = "Waiting for Google…"
        message = ""
        let session = ASWebAuthenticationSession(url:url.url!,callbackURLScheme:scheme) { [weak self] callback,error in
            Task { @MainActor in
                guard let self else { return }
                self.browserSession = nil
                guard let callback,callback.scheme == scheme,callback.host == nil,callback.path == "/oauth2redirect",
                      let items = URLComponents(url:callback,resolvingAgainstBaseURL:false)?.queryItems,
                      items.first(where:{$0.name == "state"})?.value == state,
                      let code = items.first(where:{$0.name == "code"})?.value else {
                    self.busy = false
                    self.message = error?.localizedDescription ?? "Sign-in cancelled or access declined."
                    return
                }
                do {
                    try await self.exchange(["grant_type":"authorization_code","code":code,
                                             "redirect_uri":redirect,"code_verifier":verifier])
                    let label = self.accountName.trimmingCharacters(in:.whitespacesAndNewlines)
                    self.profiles.removeAll { $0.id == self.activeID }
                    self.profiles.append(Account(id:self.activeID,name:label.isEmpty ? "Account " + String(self.profiles.count+1) : label,client:self.clientID,editing:self.twoWay))
                    self.persistProfiles()
                    self.connected = true
                    self.busy = false
                    await self.sync(library)
                } catch {
                    self.busy = false
                    self.message = error.localizedDescription
                }
            }
        }
        browserSession = session
        session.presentationContextProvider = self
        if !session.start() {
            browserSession = nil
            busy = false
            message = "Google sign-in could not open. Try again with U_player in the foreground."
        }
    }

    private struct Grant: Decodable {
        let access_token:String
        let refresh_token:String?
        let expires_in:Double
        let scope:String?
    }
    private func exchange(_ args:[String:String]) async throws {
        var form = URLComponents()
        form.queryItems = args.merging(["client_id":clientID]) { a,_ in a }.map { URLQueryItem(name:$0.key,value:$0.value) }
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B").data(using:.utf8)
        let (data,response) = try await network.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if let body = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
               body["error"] as? String == "invalid_grant" {
                signOut()
                throw SyncError("Google access expired. Sign in again to refresh your playlists.")
            }
            throw SyncError("Google authorization failed. Check your iOS client and test user settings.")
        }
        let grant = try JSONDecoder().decode(Grant.self,from:data)
        if let scopes = grant.scope, !scopes.split(separator:" ").contains(Substring(scope)) {
            throw SyncError("Approve the requested YouTube access and sign in again.")
        }
        if let refresh = grant.refresh_token { try saveCredential(refresh) }
        else if args["grant_type"] == "authorization_code" { throw SyncError("Google did not grant offline access. Please reconnect.") }
        token = grant.access_token
        expires = Date().addingTimeInterval(grant.expires_in - 90)
    }

    func signOut() {
        SecItemDelete(key as CFDictionary)
        token = ""
        expires = .distantPast
        connected = false
        changes = []
        twoWay = false
        profiles.removeAll { $0.id == activeID }
        channels = []
        activeID = UUID().uuidString
        accountName = ""
        persistProfiles()
        UserDefaults.standard.removeObject(forKey:"youtubeLastRefresh")
        message = "Signed out on this iPhone. Local playlists are unchanged."
    }

    private struct Page: Decodable {
        struct Item: Decodable {
            struct Snippet: Decodable {
                struct Resource: Decodable { let videoId:String? }
                let title:String
                let channelId:String?
                let categoryId:String?
                let channelTitle:String?
                let description:String?
                let defaultLanguage:String?
                let videoOwnerChannelTitle:String?
                let resourceId:Resource?
            }
            let id:String
            let snippet:Snippet
        }
        let items:[Item]
        let nextPageToken:String?
    }

    // Retrying reads is safe. Writes always require a fresh review after failure.
    private func readPage(_ request:URLRequest) async throws -> (Data,URLResponse) {
        for attempt in 0...2 {
            do {
                let result = try await network.data(for:request)
                let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
                if attempt == 2 || ![500,502,503,504].contains(code) { return result }
            } catch let error as URLError {
                if attempt == 2 || ![.networkConnectionLost,.timedOut,.cannotConnectToHost].contains(error.code) { throw error }
            }
            try await Task.sleep(for:.seconds(1 << attempt))
        }
        throw SyncError("Google is unavailable. Try again later.")
    }

    private func fetch(_ resource:String, query:[String:String], allowRefresh:Bool = true) async throws -> [Page.Item] {
        var all = [Page.Item]()
        var cursor:String?
        repeat {
            try Task.checkCancellation()
            if token.isEmpty || expires <= Date() {
                guard let refresh = refreshCredential() else { throw SyncError("Sign in again to reconnect YouTube.") }
                try await exchange(["grant_type":"refresh_token","refresh_token":refresh])
            }
            var options = query
            options["maxResults"] = "50"
            options["part"] = "snippet"
            options["pageToken"] = cursor
            var url = URLComponents(string:"https://www.googleapis.com/youtube/v3/" + resource)!
            url.queryItems = options.map { URLQueryItem(name:$0.key,value:$0.value) }
            var req = URLRequest(url:url.url!)
            req.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
            let (data,response) = try await readPage(req)
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 401 && allowRefresh {
                expires = .distantPast
                return try await fetch(resource, query:query,allowRefresh:false)
            }
            guard status == 200 else {
                let body = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
                let detail = body?["error"] as? [String:Any]
                throw SyncError(detail?["message"] as? String ?? "YouTube could not load your playlists.")
            }
            let page = try JSONDecoder().decode(Page.self,from:data)
            all += page.items
            cursor = page.nextPageToken
        } while cursor != nil
        return all
    }

    private func entries(_ rows:[Page.Item]) -> [(item:String, video:String, title:String)] {
        rows.compactMap { row in
            guard let video = row.snippet.resourceId?.videoId,
                  !["Private video","Deleted video"].contains(row.snippet.title) else { return nil }
            return (row.id,video,row.snippet.title)
        }
    }

    private func write(_ edit:PlaylistEdit, item:String?) async throws {
        var url = URLComponents(string:"https://www.googleapis.com/youtube/v3/playlistItems")!
        url.queryItems = [item.map { URLQueryItem(name:"id",value:$0) } ?? URLQueryItem(name:"part",value:"snippet")]
        var request = URLRequest(url:url.url!)
        request.httpMethod = item == nil ? "POST" : "DELETE"
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        if item == nil {
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            let snippet: [String:Any] = ["playlistId":edit.playlist,
                "resourceId":["kind":"youtube#video","videoId":edit.video]]
            request.httpBody = try JSONSerialization.data(withJSONObject:["snippet":snippet])
        }
        let (data,response) = try await network.data(for:request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            let body = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
            throw SyncError((body?["error"] as? [String:Any])?["message"] as? String ?? "YouTube declined the edit.")
        }
    }

    func apply(_ edit:PlaylistEdit, to library:LocalLibrary) async {
        guard connected, twoWay, !busy, changes.contains(edit), !library.loadFailed else { return }
        busy = true
        progress = "Checking playlist…"
        message = ""
        defer { busy = false }
        do {
            let rows = try await fetch("playlistItems",query:["playlistId":edit.playlist])
            guard !ignored.contains(edit.playlist), let list = library.lists.first(where: { $0.id == edit.listID }),
                  PlaylistEdit.pending(list,rows:entries(rows)).contains(edit) else {
                throw SyncError("The playlist changed.")
            }
            progress = "Updating YouTube…"
            if edit.adding {
                try await write(edit,item:nil)
            } else {
                for item in edit.itemIDs { try await write(edit,item:item) }
            }
            if let i = library.lists.firstIndex(where: { $0.id == edit.listID && $0.source?.id == edit.playlist }) {
                if edit.adding { library.lists[i].source?.local.remove(edit.video) }
                else { library.lists[i].source?.hidden.remove(edit.video) }
            }
            changes.removeAll { $0.id == edit.id }
            message = library.failure.isEmpty ? "Updated “" + edit.name + "” on YouTube." : library.failure
        } catch {
            changes = []
            message = error.localizedDescription + " Tap Sync now to check what changed before trying again."
        }
    }

    func sync(_ library:LocalLibrary, automatic:Bool = false) async {
        guard connected, !busy else { return }
        guard !library.loadFailed else { message = library.failure; return }
        if automatic, let last = UserDefaults.standard.object(forKey:"youtubeLastRefresh") as? Date,
           Date().timeIntervalSince(last) < 86400 { return }
        busy = true
        changes = []
        progress = "Loading YouTube playlists…"
        message = ""
        defer { busy = false }
        do {
            let playlists = try await fetch("playlists",query:["mine":"true"])
            channels = Set(playlists.compactMap { $0.snippet.channelId })
            var edits = [PlaylistEdit]()
            var imported = [(YouTubeSource,[Browser.Song])]()
            var skipped = 0
            for (i,item) in playlists.enumerated() {
                guard !ignored.contains(item.id), let channel = item.snippet.channelId else { continue }
                progress = "Reading playlist \(i+1) of \(playlists.count)…"
                let source = YouTubeSource(id:item.id,channel:channel,title:item.snippet.title)
                let rows = try await fetch("playlistItems",query:["playlistId":item.id])
                let songs: [Browser.Song] = rows.compactMap { row in
                    let snippet = row.snippet
                    guard let id = snippet.resourceId?.videoId,
                          id.range(of:#"^[a-zA-Z0-9_-]{11}$"#,options:.regularExpression) != nil,
                          !["Private video","Deleted video"].contains(snippet.title) else { return nil }
                    return Browser.Song(id:id,title:snippet.title,artist:snippet.videoOwnerChannelTitle ?? "YouTube")
                }
                skipped += rows.count - songs.count
                if twoWay, var list = library.lists.first(where: { $0.source?.id == source.id && $0.source?.channel == channel }) {
                    list.source?.title = source.title
                    edits += PlaylistEdit.pending(list,rows:entries(rows))
                }
                imported.append((source,songs))
            }
            if includeLikes {
                progress = "Reading liked music…"
                let videos = try await fetch("videos",query:["myRating":"like"])
                let music = videos.filter { $0.snippet.categoryId == "10" && $0.id.count == 11 }.map {
                    Browser.Song(id:$0.id,title:$0.snippet.title,artist:$0.snippet.channelTitle ?? "YouTube")
                }
                let identity = "likes-" + (activeID.isEmpty ? "primary" : activeID)
                let label = profiles.first(where: { $0.id == activeID })?.name ?? "YouTube"
                imported.append((YouTubeSource(id:identity,channel:identity,title:label + " · Liked music"),music))
            }
            try Task.checkCancellation()
            var lists = library.lists
            for (source,songs) in imported {
                if let i = lists.firstIndex(where:{$0.source?.id == source.id && $0.source?.channel == source.channel}) {
                    lists[i].merge(source,tracks:songs)
                } else {
                    var list = LocalPlaylist(name:source.title)
                    list.merge(source,tracks:songs)
                    lists.append(list)
                }
            }
            library.lists = lists
            guard library.failure.isEmpty else { throw SyncError(library.failure) }
            changes = edits
            UserDefaults.standard.set(Date(),forKey:"youtubeLastRefresh")
            message = imported.isEmpty ? "No playlists owned by this channel." : "Synced \(imported.count) playlists."
            if skipped > 0 { message += " Skipped \(skipped) unavailable tracks." }
        } catch { message = error.localizedDescription }
    }
}

struct GoogleSettings: View {
    @State private var review: PlaylistEdit?
    private var setupGuide: some View {
        List {
            Section("Before you start") {
                Text("Choose read-only or two-way sync on the previous screen first. Already have an iOS client ID for this app? Skip to step 5.")
                Text("The client ID identifies the app. You get it from Google Cloud, even if you already signed in on the YouTube Music website.")
            }
            Section("Set up Google Cloud") {
                Text("1. Open Google Cloud and select or create a project. Use the same project throughout.")
                Link("Google Cloud Console",destination:URL(string:"https://console.cloud.google.com/")!)
                Link("2. Enable YouTube Data API v3",destination:URL(string:"https://console.cloud.google.com/apis/library/youtube.googleapis.com")!)
                Text("3. In Google Auth Platform, complete Branding and Audience. For External testing, add your Google email as a test user. In Data Access, add the scope shown below.")
                Link("Open Google Auth Platform",destination:URL(string:"https://console.cloud.google.com/auth/overview")!)
                Text(sync.twoWay ? "https://www.googleapis.com/auth/youtube.force-ssl" : "https://www.googleapis.com/auth/youtube.readonly").textSelection(.enabled)
                Text("4. Go to Clients → Create client → iOS. Name it U Player and copy this installed app’s bundle ID into the Bundle ID field.")
                if let bundleID = Bundle.main.bundleIdentifier {
                    Button { UIPasteboard.general.string = bundleID } label: {
                        Label(bundleID,systemImage:"doc.on.doc").font(.body.monospaced())
                    }.accessibilityLabel("Copy bundle ID").accessibilityValue(bundleID)
                }
                Link("Open Clients",destination:URL(string:"https://console.cloud.google.com/auth/clients")!)
            }
            Section("Connect and sync") {
                Text("5. In Clients, open your iOS client and copy the full Client ID ending in .apps.googleusercontent.com. Go back to YouTube sync and paste it into iOS OAuth client ID.")
                Text("6. Tap Sign in with Google. Choose the account that owns your playlists and approve access. Enter any Authenticator code only in Google’s verification window.")
                Text("7. Keep U Player open during the first import. Tap Done, then Options → Local playlists or Classic → Library → Playlists.")
                Text("8. Tap Sync now to refresh. In two-way mode, open Review local edits and confirm each addition or removal. Daily refresh only reads changes.")
            }
            Section("Troubleshooting") {
                Text("No playlists? Check the selected YouTube channel. Only playlists you own are imported. This sync transfers playlist entries, not audio files.")
                Text("Sign-in blocked? Check that the bundle ID matches this installation, the API is enabled and your account has access to the project’s test audience.")
            }
        }.navigationTitle("Sync guide").navigationBarTitleDisplayMode(.inline)
    }

    @ObservedObject var sync: YouTubeSync
    @ObservedObject var library: LocalLibrary
    @AppStorage("googleAutoSync") private var automatic = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        setupGuide
                    } label: {
                        Label("How to get a Google client ID and sync",systemImage:"questionmark.circle")
                    }
                    Label(sync.twoWay ? "YouTube ↔ U Player" : "YouTube → U Player",systemImage:"arrow.triangle.2.circlepath")
                        .font(.headline)
                    Text("Import the playlists your YouTube channel owns, including YouTube Music playlists. Refresh brings changes to this iPhone. Only edits you confirm in two-way mode are sent to YouTube.")
                        .font(.subheadline)
                }
                if !sync.profiles.isEmpty {
                    Section("Accounts on this iPhone") {
                        ForEach(sync.profiles) { profile in
                            Button {
                                sync.selectAccount(profile)
                                Task { await sync.sync(library) }
                            } label: { Label(profile.name,systemImage:sync.activeID == profile.id ? "checkmark.circle.fill" : "person.circle") }
                            .disabled(sync.busy || (sync.connected && sync.activeID == profile.id))
                        }
                        if sync.connected { Button("Add account") { sync.selectAccount(nil) }.disabled(sync.busy) }
                        Text("Accounts share the local library. Switch accounts to refresh or edit their own playlists.").font(.footnote)
                    }
                }
                if !sync.connected {
                    Section {
                        TextField("Account label (optional)",text:$sync.accountName).disabled(sync.busy)
                        Text("Use the Google account you use for YouTube Music. Complete any two-step verification in Google’s sign-in window.")
                        Toggle("Two-way playlist sync",isOn:$sync.twoWay).disabled(sync.busy)
                        if sync.twoWay {
                            Text("Google requests broad YouTube management access. U Player uses it to add and remove songs from linked playlists after your review.")
                        }
                        if YouTubeSync.bundledClient.isEmpty || sync.clientID != YouTubeSync.bundledClient {
                        Text("Paste the iOS OAuth client ID from Google Cloud. Keep passwords and verification codes in Google’s sign-in window.")
                            .font(.footnote)
                        TextField("iOS OAuth client ID",text:$sync.clientID,axis:.vertical)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(sync.busy)
                        if !sync.clientID.isEmpty {
                            if sync.validClientID {
                                Label("Client ID format looks right",systemImage:"checkmark.circle").foregroundStyle(.green)
                            } else {
                                Text("Copy the full Client ID ending in .apps.googleusercontent.com. Check that you copied the client ID instead of the bundle ID.").foregroundStyle(.orange)
                            }
                        }
                        }
                        Button("Sign in with Google") { sync.login(library) }
                            .disabled(sync.busy || !sync.validClientID)
                    } header: { Text("Connect your channel") }
                    footer: {
                        Text("Never paste a password or client secret. The login is stored in this iPhone’s Keychain.")
                    }
                } else {
                    Section {
                        Text(sync.twoWay ? "Two-way · Review edits before sending" : "Read-only · Sign out and reconnect to enable two-way sync")
                        Button("Sync now") { Task { await sync.sync(library) } }.disabled(sync.busy)
                        Toggle("Refresh daily when opened",isOn:$automatic)
                        Toggle("Import liked music on refresh",isOn:$sync.includeLikes).disabled(sync.busy)
                        Text("Imports liked YouTube videos categorized as Music. Your local favorites stay separate.").font(.footnote)
                        NavigationLink("Manage playlist sync") {
                            ManageLists(sync:sync,library:library)
                        }
                        if let date = UserDefaults.standard.object(forKey:"youtubeLastRefresh") as? Date {
                            LabeledContent("Last sync") { Text(date.formatted(date:.abbreviated,time:.shortened)) }
                        }
                    }
                }
                if sync.busy { ProgressView(sync.progress) }
                if !sync.message.isEmpty { Text(sync.message).font(.subheadline).textSelection(.enabled) }
                if sync.connected && sync.twoWay {
                    Section {
                        if sync.changes.isEmpty { Text("Tap Sync now after editing an imported playlist to check for changes.") }
                        ForEach(sync.changes) { change in
                            Button {
                                review = change
                            } label: {
                                VStack(alignment:.leading) {
                                    Text(change.adding ? "Add to " + change.name : "Remove from " + change.name)
                                    Text(change.title).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }.disabled(sync.busy)
                        }
                    } header: { Text("Review local edits") } footer: {
                        Text("Earlier local edits can appear here. Use Manage playlist sync to publish names or order. Files and whole-playlist deletions stay local. Changes may be visible to others on shared or public playlists.")
                    }
                }
                Section {
                    if sync.connected { Button("Sign out",role:.destructive) { sync.signOut() }.disabled(sync.busy) }
                    Link("Manage access in Google",destination:URL(string:"https://myaccount.google.com/connections")!)
                    Link("Google privacy policy",destination:URL(string:"https://policies.google.com/privacy")!)
                    Link("YouTube terms",destination:URL(string:"https://www.youtube.com/t/terms")!)
                } footer: {
                    Text("Signing out removes this login. To revoke access, use Google’s account settings. Delete imported playlists under Library → Playlists. Local deletion does not change YouTube. Linked playlists may return on the next sync.")
                }
            }
            .alert(item:$review) { edit in
                let summary = edit.adding ? "Add this song to the YouTube playlist?" : "Remove all " + String(edit.itemIDs.count) + " matching entries from this YouTube playlist?"
                let action = { Task { await sync.apply(edit,to:library) }; return () }
                return Alert(title:Text(summary),message:Text(edit.name + "\n" + edit.title + "\n" + edit.video),
                             primaryButton:edit.adding ? .default(Text("Add"),action:action) : .destructive(Text("Remove"),action:action),
                             secondaryButton:.cancel())
            }
            .navigationTitle("YouTube sync")
            .toolbar { Button("Done") { dismiss() } }
        }.preferredColorScheme(.dark)
    }
}

private struct PlaylistOperation:Identifiable {
    enum Kind { case create, rename, order }
    let kind:Kind
    let list:LocalPlaylist
    let id = UUID()
    var explanation:String {
        switch kind {
        case .create: return "Create a private YouTube playlist named “\(list.name)”? Review individual song additions after the next refresh."
        case .rename: return "Rename “\(list.source?.title ?? "")” to “\(list.name)” on YouTube?"
        case .order: return "Apply the local order of \(list.songs.count) songs to “\(list.name)” on YouTube? This may take several requests."
        }
    }
}

private struct ManageLists:View {
    @ObservedObject var sync:YouTubeSync
    @ObservedObject var library:LocalLibrary
    @State private var review:PlaylistOperation?
    var body:some View {
        List {
            if sync.busy { ProgressView(sync.progress) }
            if !sync.message.isEmpty { Text(sync.message).font(.footnote) }
            Button("Refresh playlists") { Task { await sync.sync(library) } }.disabled(sync.busy)
            ForEach(library.lists) { list in
                if let source = list.source, sync.channels.contains(source.channel) {
                    Section {
                        Toggle("Sync this playlist",isOn:Binding(get:{ !sync.ignored.contains(source.id) },
                            set:{ sync.setSync(source.id,enabled:$0) }))
                        if sync.twoWay && !sync.ignored.contains(source.id) {
                            if source.title != list.name {
                                Button("Publish local name") { review = .init(kind:.rename,list:list) }
                            }
                            if source.customOrder {
                                Button("Publish track order") { review = .init(kind:.order,list:list) }
                            }
                        }
                    } header: { Text(list.name) }.disabled(sync.busy)
                } else if list.source == nil && sync.twoWay {
                    Section(list.name) {
                        Button("Create private playlist on YouTube") { review = .init(kind:.create,list:list) }.disabled(sync.busy)
                    }
                }
            }
        }.navigationTitle("Playlist sync")
        .alert(item:$review) { operation in
            Alert(title:Text("Update YouTube?"),message:Text(operation.explanation),
                  primaryButton:.default(Text("Confirm")) { Task { await sync.publish(operation,library:library) } },
                  secondaryButton:.cancel())
        }
    }
}

private extension YouTubeSync {
    func mutate(_ path:String,method:String,part:String,body:[String:Any]) async throws -> Data {
        var request = URLRequest(url:URL(string:"https://www.googleapis.com/youtube/v3/" + path + "?part=" + part)!)
        request.httpMethod = method
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject:body)
        let (data,response) = try await network.data(for:request)
        guard let status = (response as? HTTPURLResponse)?.statusCode,(200..<300).contains(status) else {
            let body = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
            throw SyncError((body?["error"] as? [String:Any])?["message"] as? String ?? "YouTube declined the request.")
        }
        return data
    }

    func publish(_ operation:PlaylistOperation,library:LocalLibrary) async {
        guard !busy, connected, twoWay, !library.loadFailed, library.failure.isEmpty else { return }
        busy = true
        progress = "Checking YouTube…"
        defer { busy = false }
        let list = operation.list
        let conflict = SyncError("Playlist changed. Refresh and review the current version.")
        func index() throws -> Int {
            guard let i = library.lists.firstIndex(where: { $0.id == list.id }),
                  library.lists[i].name == list.name, library.lists[i].songs == list.songs,
                  library.lists[i].source?.id == list.source?.id else { throw conflict }
            return i
        }
        do {
            let owned = try await fetch("playlists",query:["mine":"true"])
            _ = try index()
            if operation.kind == .create {
                guard list.source == nil else { throw conflict }
                let data = try await mutate("playlists",method:"POST",part:"snippet,status",
                    body:["snippet":["title":list.name],"status":["privacyStatus":"private"]])
                let result = try JSONDecoder().decode(Page.Item.self,from:data)
                guard let channel = result.snippet.channelId else { throw conflict }
                let i = try index()
                var link = YouTubeSource(id:result.id,channel:channel,title:result.snippet.title)
                link.local = Set(list.songs.map(\.id))
                library.lists[i].source = link
                channels.insert(channel)
                message = "Private playlist created. Refresh and review song additions."
            } else {
                guard let link = list.source, !ignored.contains(link.id),
                      let remote = owned.first(where: { $0.id == link.id && $0.snippet.channelId == link.channel }),
                      remote.snippet.title == link.title else { throw conflict }
                if operation.kind == .rename {
                    var snippet = ["title":list.name,"description":remote.snippet.description ?? ""]
                    snippet["defaultLanguage"] = remote.snippet.defaultLanguage
                    _ = try await mutate("playlists",method:"PUT",part:"snippet",body:["id":link.id,"snippet":snippet])
                    let i = try index()
                    library.lists[i].source?.title = list.name
                    message = "Playlist renamed."
                } else {
                    let rows = try await fetch("playlistItems",query:["playlistId":link.id])
                    let videos = rows.compactMap { $0.snippet.resourceId?.videoId }
                    let desired = list.songs.map(\.id)
                    guard videos.count == rows.count, Set(videos).count == rows.count,
                          desired.count == rows.count, Set(videos) == Set(desired),
                          link.remoteOrder == videos else {
                        throw SyncError("Refresh before reordering. Both playlists need the same songs without duplicates or unavailable tracks.")
                    }
                    var current = videos
                    for (position,video) in desired.enumerated() where current[position] != video {
                        _ = try index()
                        guard let from = current.firstIndex(of:video), let original = videos.firstIndex(of:video) else { throw conflict }
                        progress = "Moving song \(position+1) of \(desired.count)…"
                        let snippet:[String:Any] = ["playlistId":link.id,"position":position,
                            "resourceId":["kind":"youtube#video","videoId":video]]
                        _ = try await mutate("playlistItems",method:"PUT",part:"snippet",
                            body:["id":rows[original].id,"snippet":snippet])
                        current.insert(current.remove(at:from),at:position)
                    }
                    let i = try index()
                    library.lists[i].source?.remoteOrder = desired
                    library.lists[i].source?.customOrder = false
                    message = "Published track order."
                }
                changes.removeAll { $0.playlist == link.id }
            }
            if !library.failure.isEmpty { message = library.failure }
        } catch { message = error.localizedDescription + " Refresh before retrying. Some changes may already be online." }
    }
}
