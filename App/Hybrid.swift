import SwiftUI
import WebKit

@MainActor
final class MusicSite: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let home = URL(string:"https://music.youtube.com/")!
    let page:WKWebView
    weak var browser:Browser?
    @Published var error:String?
    @Published var loading = true
    @Published var back = false
    private var history:NSKeyValueObservation?

    override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        page = WKWebView(frame:.zero,configuration:config)
        super.init()
        page.navigationDelegate = self
        page.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
        page.allowsBackForwardNavigationGestures = true
        page.scrollView.keyboardDismissMode = .onDrag
        history = page.observe(\.canGoBack,options:[.new]) { [weak self] page,_ in
            Task { @MainActor in self?.back = page.canGoBack }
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
        if page.url == nil && error == nil { open() }
    }

    func open(_ path:String = "") {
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
            browser?.showGoogle = true
            return
        }
        if host == "music.youtube.com",url.path == "/watch",
           let id = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="v"})?.value,
           id.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil {
            decisionHandler(.cancel)
            loading = false
            select([Browser.Song(id:id,title:"YouTube Music",artist:"YouTube Music")],id:id)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) { loading = false }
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
              let data = message.body as? [String:Any], let id = data["id"] as? String,
              let rows = data["tracks"] as? [[String:String]], rows.count <= 500 else { return }
        let songs = rows.compactMap { row -> Browser.Song? in
            guard let key = row["id"],key.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil,
                  let title = row["title"], let artist = row["artist"] else { return nil }
            return Browser.Song(id:key,title:String(title.prefix(300)),artist:String(artist.prefix(180)))
        }
        select(songs,id:id)
    }

    private func select(_ tracks:[Browser.Song],id:String) {
        guard let browser,let index = tracks.firstIndex(where:{$0.id == id}) else { return }
        guard browser.ready else { browser.issues.send("Playback is still preparing. Tap the song again."); return }
        browser.stopRadio()
        browser.queue = tracks
        browser.play(index)
        browser.expanded = true
    }
}

struct HybridShell:View {
    @ObservedObject var browser:Browser
    @StateObject private var site = MusicSite()
    @AppStorage("useMusicSite") private var hybrid = true
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:20) {
                Button { site.page.goBack() } label: { Image(systemName:"chevron.left") }
                    .disabled(!site.back).accessibilityLabel("Back")
                Button { site.open() } label: { Label("Music",systemImage:"music.note").bold() }
                Spacer()
                Button { site.open("library") } label: { Image(systemName:"books.vertical") }.accessibilityLabel("YouTube Music library")
                Menu {
                    Button("Reload",systemImage:"arrow.clockwise") { site.page.reload() }
                    Button("Local playlists",systemImage:"music.note.list") { browser.playlists() }
                    Button("Google playlist sync",systemImage:"arrow.triangle.2.circlepath") { browser.showGoogle=true }
                    Button("Classic interface",systemImage:"rectangle.grid.2x2") { hybrid=false }
                } label: { Image(systemName:"ellipsis.circle").frame(width:36,height:44) }
            }.padding(.horizontal,16)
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
            if let song = browser.selected {
                HStack(spacing:14) {
                    Button { browser.expanded=true } label: { SongRow(song:song) }
                    Button { browser.control("toggle") } label: {
                        Image(systemName:browser.showPause ? "pause.fill":"play.fill").frame(width:38,height:44)
                    }.accessibilityLabel(browser.showPause ? "Pause":"Play")
                    Button { browser.step(1) } label: { Image(systemName:"forward.end.fill").frame(width:38,height:44) }
                        .disabled(!browser.canAdvance).accessibilityLabel("Next track")
                }.padding(.horizontal,16).padding(.vertical,8).background(.thinMaterial)
            }
        }.foregroundStyle(.white).background(.black)
        .onAppear { browser.prepareDiscovery(); site.connect(browser) }
        .onDisappear { site.disconnect() }
    }
}
