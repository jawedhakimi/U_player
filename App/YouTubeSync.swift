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

// Read-only YouTube Data API. OAuth credentials never enter either web player.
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
    private let scope = "https://www.googleapis.com/auth/youtube.readonly"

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

    func login(_ library:LocalLibrary) {
        guard !busy else { return }
        clientID = clientID.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clientID.range(of:#"^[0-9]+-[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$"#,
                            options:.regularExpression) != nil else {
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
            throw SyncError("Allow read-only YouTube access to import playlists.")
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
            UserDefaults.standard.set(Date(),forKey:"youtubeLastRefresh")
            message = imported.isEmpty ? "No playlists owned by this channel." : "Synced \(imported.count) playlists."
            if skipped > 0 { message += " Skipped \(skipped) unavailable tracks." }
        } catch { message = error.localizedDescription }
    }
}

struct GoogleSettings: View {
    @ObservedObject var sync: YouTubeSync
    @ObservedObject var library: LocalLibrary
    @AppStorage("googleAutoSync") private var automatic = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("YouTube → U_player",systemImage:"arrow.down.circle.fill")
                        .font(.headline)
                    Text("Import playlists you own. Changes on this iPhone never update YouTube. Your local additions stay when you refresh.")
                        .font(.subheadline)
                }
                if !sync.connected {
                    Section {
                        TextField("iOS OAuth client ID",text:$sync.clientID,axis:.vertical)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(sync.busy)
                        Button("Sign in with Google") { sync.login(library) }
                            .disabled(sync.busy || sync.clientID.isEmpty)
                    } header: { Text("Connect your channel") }
                    footer: {
                        Text("Use the public client ID for \(Bundle.main.bundleIdentifier ?? "U_player"). Never paste a password or client secret. Google will ask for read-only access. The login is stored in this iPhone’s Keychain.")
                    }
                } else {
                    Section {
                        Button("Sync now") { Task { await sync.sync(library) } }.disabled(sync.busy)
                        Toggle("Refresh daily when opened",isOn:$automatic)
                        if let date = UserDefaults.standard.object(forKey:"youtubeLastRefresh") as? Date {
                            LabeledContent("Last sync") { Text(date.formatted(date:.abbreviated,time:.shortened)) }
                        }
                    }
                }
                if sync.busy { ProgressView(sync.progress) }
                if !sync.message.isEmpty { Text(sync.message).font(.subheadline).textSelection(.enabled) }
                Section {
                    if sync.connected { Button("Sign out",role:.destructive) { sync.signOut() }.disabled(sync.busy) }
                    Link("Manage access in Google",destination:URL(string:"https://myaccount.google.com/connections")!)
                    Link("Google privacy policy",destination:URL(string:"https://policies.google.com/privacy")!)
                    Link("YouTube terms",destination:URL(string:"https://www.youtube.com/t/terms")!)
                } footer: {
                    Text("Signing out removes this login. To revoke access, use Google’s account settings. Delete imported playlists under Library → Playlists. Local deletion does not change YouTube. Linked playlists may return on the next sync.")
                }
            }
            .navigationTitle("YouTube sync")
            .toolbar { Button("Done") { dismiss() } }
        }.preferredColorScheme(.dark)
    }
}
