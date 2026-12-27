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
    @Published var clientID = UserDefaults.standard.string(forKey:"googleIOSClient") ?? ""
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
         kSecAttrAccount as String:clientID]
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
                    UserDefaults.standard.set(self.clientID,forKey:"googleIOSClient")
                    UserDefaults.standard.set(self.twoWay,forKey:"youtubeTwoWay")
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
        UserDefaults.standard.removeObject(forKey:"youtubeTwoWay")
        message = "Signed out on this iPhone. Local playlists are unchanged."
    }

    private struct Page: Decodable {
        struct Item: Decodable {
            struct Snippet: Decodable {
                struct Resource: Decodable { let videoId:String? }
                let title:String
                let channelId:String?
                let videoOwnerChannelTitle:String?
                let resourceId:Resource?
            }
            let id:String
            let snippet:Snippet
        }
        let items:[Item]
        let nextPageToken:String?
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
            let (data,response) = try await network.data(for:req)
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
            guard let list = library.lists.first(where: { $0.id == edit.listID }),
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
        progress = "Loading YouTube playlists…"
        message = ""
        defer { busy = false }
        do {
            let playlists = try await fetch("playlists",query:["mine":"true"])
            changes = []
            var edits = [PlaylistEdit]()
            var imported = [(YouTubeSource,[Browser.Song])]()
            var skipped = 0
            for (i,item) in playlists.enumerated() {
                guard let channel = item.snippet.channelId else { continue }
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
                if !sync.connected {
                    Section {
                        Text("Use the Google account you use for YouTube Music. Complete any two-step verification in Google’s sign-in window.")
                        Toggle("Two-way playlist sync",isOn:$sync.twoWay).disabled(sync.busy)
                        if sync.twoWay {
                            Text("Google requests broad YouTube management access. U Player uses it to add and remove songs from linked playlists after your review.")
                        }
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
                        Button("Sign in with Google") { sync.login(library) }
                            .disabled(sync.busy || !sync.validClientID)
                    } header: { Text("Connect your channel") }
                    footer: {
                        Text("This build needs a Google iOS client ID before sign-in. Enter the public client ID for \(Bundle.main.bundleIdentifier ?? "U_player"). Never paste a password or client secret. The login is stored in this iPhone’s Keychain.")
                    }
                } else {
                    Section {
                        Text(sync.twoWay ? "Two-way · Review edits before sending" : "Read-only · Sign out and reconnect to enable two-way sync")
                        Button("Sync now") { Task { await sync.sync(library) } }.disabled(sync.busy)
                        Toggle("Refresh daily when opened",isOn:$automatic)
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
                        Text("Earlier local edits can appear here. Playlist names, order, local files and whole-playlist deletions stay on this device. Changes may be visible to others on shared or public playlists.")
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
