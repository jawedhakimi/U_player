import SwiftUI
import WebKit

@MainActor
final class MusicSite: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
    static let home = URL(string:"https://music.youtube.com/")!
    let page:WKWebView
    weak var browser:Browser?
    @Published var error:String?
    @Published var loading = true
    struct Login:Identifiable {
        let id = UUID()
        let request:URLRequest
    }
    @Published var login:Login?
    private var installedRules = false
    @Published var searching = false
    @Published var filter = "all"
    private var address:NSKeyValueObservation?

    override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        page = WKWebView(frame:.zero,configuration:config)
        super.init()
        page.navigationDelegate = self
        page.customUserAgent = Self.agent
        page.allowsBackForwardNavigationGestures = true
        page.scrollView.keyboardDismissMode = .onDrag
        address = page.observe(\.url,options:[.new]) { [weak self] page,_ in
            Task { @MainActor in
                self?.searching = page.url?.path == "/search"
                if page.url?.path != "/search" { self?.filter = "all" }
            }
        }
        // Only the existing native playback pipeline should produce sound.
        page.setAllMediaPlaybackSuspended(true,completionHandler:nil)
        guard let file = Bundle.main.url(forResource:"MusicBridge",withExtension:"js"),
              let source = try? String(contentsOf:file,encoding:.utf8) else {
            error = "Music controls unavailable. Switch to Classic."
            loading = false
            return
        }
        let controller = page.configuration.userContentController
        controller.addUserScript(WKUserScript(source:source,injectionTime:.atDocumentStart,forMainFrameOnly:true))
    }

    func connect(_ player:Browser) {
        browser = player
        let controller = page.configuration.userContentController
        controller.removeScriptMessageHandler(forName:"musicSelection")
        controller.add(self,name:"musicSelection")
        guard let rules = player.siteRules else { return }
        if !installedRules {
            controller.add(rules)
            installedRules = true
        }
        if page.url == nil && error == nil { open() }
    }

    func open(_ path:String = "") {
        guard installedRules else { return }
        error = nil
        loading = true
        page.load(URLRequest(url:Self.home.appendingPathComponent(path)))
    }

    func disconnect() {
        page.configuration.userContentController.removeScriptMessageHandler(forName:"musicSelection")
        page.stopLoading()
    }

    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,
                 decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard action.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
        guard let url = action.request.url, url.scheme == "https", let host = url.host,
              ["music.youtube.com","consent.youtube.com","consent.google.com","accounts.google.com"].contains(host)
        else { decisionHandler(.cancel); loading = false; return }
        if host == "accounts.google.com" {
            decisionHandler(.cancel)
            loading = false
            login = Login(request:action.request)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        loading = false
        if webView.url?.path == "/search" { applyFilter() }
    }

    func applyFilter() {
        guard page.url?.host == "music.youtube.com" else { return }
        page.callAsyncJavaScript("window.uMusicFilter?.(value)",arguments:["value":filter],in:nil,in:.page)
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError failure:Error) {
        guard (failure as NSError).code != NSURLErrorCancelled else { return }
        loading = false
        error = failure.localizedDescription
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError failure:Error) {
        self.webView(webView,didFailProvisionalNavigation:navigation,withError:failure)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
        loading = false
        error = "YouTube Music closed unexpectedly."
    }

    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === page,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == "music.youtube.com",
              let data = message.body as? [String:Any], let browser else { return }
        if let action = data["action"] as? String {
            switch action {
            case "toggle": browser.control("toggle")
            case "next": browser.step(1)
            case "previous":
                if browser.index > 0 { browser.step(-1) } else { browser.control("seek",0) }
            case "seek":
                if let value = data["value"] as? Double, value.isFinite {
                    browser.control("seek",min(browser.track.duration,max(0,value)))
                }
            case "shuffle": browser.shuffle.toggle()
            case "repeat":
                switch browser.repeatMode {
                case .off: browser.repeatMode = .all
                case .all: browser.repeatMode = .one
                case .one: browser.repeatMode = .off
                }
            default: break
            }
            return
        }
        guard let id = data["id"] as? String,
              let rows = data["tracks"] as? [[String:String]], rows.count <= 500 else { return }
        let songs = rows.compactMap { row -> Browser.Song? in
            guard let key = row["id"],key.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil,
                  let title = row["title"], let artist = row["artist"] else { return nil }
            let seconds = row["seconds"].flatMap(Int.init).flatMap { (1...86400).contains($0) ? $0 : nil }
            return Browser.Song(id:key,title:String(title.prefix(300)),artist:String(artist.prefix(180)),lengthSeconds:seconds)
        }
        select(songs,id:id,direct:data["direct"] as? Bool == true)
    }

    private func select(_ tracks:[Browser.Song],id:String,direct:Bool) {
        guard let browser,let index = tracks.firstIndex(where:{$0.id == id}) else { return }
        guard browser.ready else { browser.issues.send("Playback is still preparing. Tap the song again."); return }
        if browser.selected?.id == id && !browser.offlineQueue {
            if direct {
                browser.expanded = true
                if !browser.showPause { browser.control("toggle") }
            }
            sync()
            return
        }
        browser.stopRadio()
        browser.queue = tracks
        browser.play(index)
        browser.expanded = true
        sync()
    }

    func sync() {
        guard let browser,!browser.offlineQueue,let song = browser.selected,!song.localOnly,page.url?.host == "music.youtube.com" else { return }
        let state:[String:Any] = ["id":song.id,"playing":browser.showPause,"position":browser.track.position,"duration":browser.track.duration]
        page.callAsyncJavaScript("window.uNativeState?.(state)",arguments:["state":state],in:nil,in:.page)
    }
}

private struct SiteOptions:View, Equatable {
    let browser:Browser
    let site:MusicSite
    @AppStorage("useMusicSite") private var hybrid = false
    static func == (lhs:Self,rhs:Self) -> Bool { lhs.browser === rhs.browser && lhs.site === rhs.site }
    var body:some View {
        Menu {
            Button("Settings",systemImage:"slider.horizontal.3") { browser.showStudio = true }
            Button("Reload",systemImage:"arrow.clockwise") { site.page.reload() }
            Button("Local playlists",systemImage:"music.note.list") { browser.playlists() }
            Button("YouTube Music library",systemImage:"books.vertical") { site.open("library") }
            Button("Classic interface",systemImage:"rectangle.grid.2x2") { hybrid=false }
        } label: { Image(systemName:"ellipsis.circle").frame(width:36,height:44) }.accessibilityLabel("Options")
    }
}

struct HybridShell:View {
    @ObservedObject var browser:Browser
    @StateObject private var site = MusicSite()
    @AppStorage("useMusicSite") private var hybrid = false
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:16) {
                Button { site.open() } label: {
                    Label("Home",systemImage:"house.fill").frame(minHeight:44)
                }.accessibilityHint("Return to the music home page")
                Spacer()
                if site.searching {
                    Menu {
                        Picker("Filter loaded results", selection:$site.filter) {
                            Text("All results").tag("all")
                            Text("Music only").tag("music")
                            Text("1M+ views or plays").tag("popular")
                            Text("Under 4 minutes").tag("short")
                            Text("4–20 minutes").tag("medium")
                            Text("Over 20 minutes").tag("long")
                        }
                    } label: {
                        Label("Filters",systemImage:site.filter == "all" ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .frame(height:44)
                    }.accessibilityLabel("Filter search results")
                    .onChange(of:site.filter) { _,_ in site.applyFilter() }
                }
                SiteOptions(browser:browser,site:site).equatable()
                Button { browser.showGoogle = true } label: {
                    Image(systemName:"person.crop.circle").font(.title2).frame(width:44,height:44)
                }.accessibilityLabel("Google sign-in and playlist sync")
            }.font(.subheadline.weight(.semibold)).padding(.horizontal,16)
            ZStack {
                Page(web:site.page)
                if site.loading { ProgressView().padding().background(.ultraThinMaterial,in:Circle()) }
                if let error = site.error {
                    ContentUnavailableView {
                        Label("YouTube Music unavailable",systemImage:"wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("Try again") { site.open() }
                        Button("Classic interface") { hybrid=false }
                    }.background(.black)
                }
            }
            HStack(spacing:0) {
                if let song = browser.selected {
                    Button { browser.expanded = true } label: {
                        Label(song.title,systemImage:"chevron.up").lineLimit(1)
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }
                    MiniControls(browser:browser,song:song)
                }
                Button { browser.showDownloads=true } label: {
                    if browser.selected == nil { Label("Downloads",systemImage:"arrow.down.circle").frame(maxWidth:.infinity) }
                    else { Image(systemName:"arrow.down.circle").frame(width:44,height:44) }
                }.accessibilityLabel("Downloads")
            }.font(.subheadline.weight(.medium)).padding(.horizontal,8).frame(height:50).background(.thinMaterial)
        }.foregroundStyle(.white).background(.black)
        .onAppear { browser.prepareDiscovery(); site.connect(browser) }
        .onChange(of:browser.track) { old, next in
            if old.title != next.title || old.duration != next.duration ||
                old.position.rounded(.down) != next.position.rounded(.down) { site.sync() }
        }
        .onChange(of:browser.showPause) { _,_ in site.sync() }
        .onChange(of:browser.ready) { _,ready in if ready { site.connect(browser) } }
        .onChange(of:browser.status,initial:true) { _,status in
            if !browser.ready && status.contains("disabled") { site.error = status; site.loading = false }
        }
        .sheet(item:$site.login,onDismiss:{ site.page.reload() }) { login in
            MusicLogin(request:login.request)
        }
        .onDisappear { site.disconnect() }
    }
}

// Independent, silent Music radio page. Never navigate the user's search page.
@MainActor
final class MusicRadio {
    let page:WKWebView
    init() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.allowsInlineMediaPlayback = true
        page = WKWebView(frame:.zero,configuration:config)
        page.customUserAgent = MusicSite.agent
        page.setAllMediaPlaybackSuspended(true,completionHandler:nil)
    }

    func tracks(_ seed:String) async -> [Browser.Song] {
        guard !Task.isCancelled,seed.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil,
              let url = URL(string:"https://music.youtube.com/watch?v=\(seed)&list=RDAMVM\(seed)"),
              let file = Bundle.main.url(forResource:"Radio",withExtension:"js"),
              let source = try? String(contentsOf:file,encoding:.utf8) else { return [] }
        page.load(URLRequest(url:url))
        for _ in 0..<18 {
            do { try await Task.sleep(for:.milliseconds(600)) } catch { return [] }
            guard !Task.isCancelled else { return [] }
            let result:String? = await withCheckedContinuation { continuation in
                page.callAsyncJavaScript(source,arguments:["seed":seed],in:nil,in:.page) { response in
                    continuation.resume(returning:(try? response.get()) as? String)
                }
            }
            if let raw = result,
               let songs = try? JSONDecoder().decode([Browser.Song].self,from:Data(raw.utf8)), !songs.isEmpty {
                return songs
            }
        }
        return []
    }
}

// The sign-in view has no scripts, message handlers, content filters or
// custom browser identity. WebKit manages the persistent session itself.
private struct MusicLogin:View {
    let request:URLRequest
    @Environment(\.dismiss) private var dismiss
    @State private var host = "accounts.google.com"
    @State private var failure:String?
    var body:some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView("Sign-in unavailable",systemImage:"person.crop.circle.badge.exclamationmark",
                                           description:Text(failure))
                } else {
                    AccountPage(request:request,host:$host,failure:$failure) { dismiss() }
                }
            }
            .navigationTitle(host)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct AccountPage:UIViewRepresentable {
    let request:URLRequest
    @Binding var host:String
    @Binding var failure:String?
    let finish:()->Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> WKWebView {
        let page = WKWebView()
        page.navigationDelegate = context.coordinator
        page.load(request)
        return page
    }
    func updateUIView(_ page:WKWebView,context:Context) {}
    final class Coordinator:NSObject,WKNavigationDelegate {
        let owner:AccountPage
        init(_ owner:AccountPage) { self.owner = owner }
        func webView(_ page:WKWebView,decidePolicyFor action:WKNavigationAction,
                     decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
            guard action.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
            guard let url = action.request.url, url.scheme == "https", let host = url.host,
                  ["accounts.google.com","accounts.youtube.com","consent.google.com","consent.youtube.com",
                   "www.youtube.com","youtube.com","music.youtube.com","myaccount.google.com"].contains(host)
            else {
                decisionHandler(.cancel)
                owner.failure = "This sign-in step requires a different browser."
                return
            }
            owner.host = host
            decisionHandler(.allow)
        }
        func webView(_ page:WKWebView,didFinish navigation:WKNavigation!) {
            if page.url?.host == "music.youtube.com" { owner.finish() }
        }
        func webView(_ page:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
            if (error as NSError).code != NSURLErrorCancelled { owner.failure = error.localizedDescription }
        }
    }
}

struct MiniControls:View {
    @ObservedObject var browser:Browser
    let song:Browser.Song
    @AppStorage("likedTracks") private var likes = Data()
    var body:some View {
        let keys = (try? JSONDecoder().decode(Set<String>.self,from:likes)) ?? []
        let key = song.url.absoluteString
        HStack(spacing:0) {
            Button {
                var updated = keys
                if !updated.insert(key).inserted { updated.remove(key) }
                likes = (try? JSONEncoder().encode(updated)) ?? likes
                browser.rankSongs()
            } label: {
                Image(systemName:keys.contains(key) ? "heart.fill":"heart").frame(width:44,height:44)
            }.accessibilityLabel(keys.contains(key) ? "Remove favorite":"Add to favorites")
            Button {
                if browser.index > 0 { browser.step(-1) } else { browser.control("seek",0) }
            } label: {
                Image(systemName:"backward.end.fill").frame(width:44,height:44)
            }.accessibilityLabel(browser.index > 0 ? "Previous track":"Restart track")
            Button { browser.control("toggle") } label: {
                Image(systemName:browser.showPause ? "pause.fill":"play.fill").frame(width:44,height:44)
            }.accessibilityLabel(browser.showPause ? "Pause":"Play")
            Button { browser.step(1) } label: {
                Image(systemName:"forward.end.fill").frame(width:44,height:44)
            }.disabled(!browser.canAdvance).accessibilityLabel("Next track")
        }.font(.system(size:17)).buttonStyle(.plain)
    }
}
