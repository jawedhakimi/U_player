import SwiftUI
import WebKit

private enum MusicTab: String, CaseIterable {
    case home = "Home", new = "New", radio = "Radio", library = "Library", search = "Search"
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .new: "square.grid.2x2.fill"
        case .radio: "dot.radiowaves.left.and.right"
        case .library: "music.note.list"
        case .search: "magnifyingglass"
        }
    }
}

private extension View {
    @ViewBuilder func floatingCapsule() -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.ultraThinMaterial,in:Capsule()).overlay(Capsule().stroke(.white.opacity(0.18)))
        }
    }
}

struct MusicShell: View {
    @ObservedObject var browser: Browser
    @ObservedObject var library: LocalLibrary
    @AppStorage("useMusicSite") private var hybrid = false
    @State private var tab = MusicTab.home
    @State private var query = ""
    @State private var chart: HitList?
    @State private var history = false
    @State private var confirmClear = false
    @State private var pendingSearch: String?
    private var recent: [Browser.Song] { browser.recent }
    private let stations = ["Afghan Pop","Persian Hits","Chill Mix","Dance Radio","Acoustic"]
    private let mixes = ["Yousef Zamani Na Engari","YT music chill","YT music Shaad","Afghan classics"]
    private var essentials: [Browser.Song] {
        var seen = Set<String>()
        return (recent + library.lists.flatMap(\.songs)).filter { seen.insert($0.id).inserted }
    }
    private var caption: String {
        var artists = [String]()
        for song in essentials where !artists.contains(song.artist) && song.artist != "YouTube" {
            artists.append(song.artist)
            if artists.count == 4 { break }
        }
        let names = artists.isEmpty ? ["Javid Sharif","Reza Malekzadeh","Feruza Jumaniyozova","Naweed Neda"] : artists
        return names.joined(separator:", ") + " and more"
    }
    private func find(_ text: String) {
        query = text
        tab = .search
        if browser.ready { browser.search(text) } else { pendingSearch = text }
    }
    private func start(_ songs:[Browser.Song], _ at:Int = 0) {
        guard songs.indices.contains(at), browser.ready else { return }
        browser.stopRadio()
        browser.queue = songs
        browser.play(at)
        browser.expanded = true
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment:.bottom) {
                if tab == .search {
                    VStack(alignment:.leading,spacing:22) {
                        header
                        SongSearch(browser:browser,query:$query)
                    }
                } else {
                    ScrollView(showsIndicators:false) {
                        VStack(alignment:.leading,spacing:0) {
                            header.padding(.bottom,24)
                            switch tab {
                            case .home:
                                DiscoveryBar(browser:browser)
                                if !browser.dailyMix.isEmpty {
                                    Button { start(browser.dailyMix) } label: {
                                        HStack(spacing:14) {
                                            Image(systemName:"waveform.path.ecg").font(.title)
                                            VStack(alignment:.leading) {
                                                Text("Daily Mix").font(.headline)
                                                Text(browser.dailyMix.prefix(3).map(\.artist).joined(separator:" · ")).font(.caption).lineLimit(1)
                                            }
                                            Spacer()
                                            Image(systemName:"play.circle.fill").font(.title)
                                        }.padding().background(.indigo.opacity(0.35),in:RoundedRectangle(cornerRadius:18))
                                    }.padding(.horizontal,20).padding(.bottom,20)
                                }
                                section("Top Picks for You")
                                features(geo.size.width)
                                recentStrip(geo.size.width)
                                if !browser.suggestions.isEmpty { suggestedStrip(geo.size.width) }
                                DiscoveryShelves(browser:browser)
                                strip("Stations for You",stations,geo.size.width,offset:3)
                            case .new:
                                section("New Music")
                                features(geo.size.width,new:true)
                                strip("Fresh Releases",["New Afghan hits","New Persian pop","New global hits","New dance music"],geo.size.width,offset:2)
                            case .radio:
                                DiscoveryBar(browser:browser)
                                DiscoveryShelves(browser:browser)
                                strip("Stations for You",stations,geo.size.width,offset:3)
                                strip("By Mood",["Feel Good","Deep Focus","Late Night","Workout"],geo.size.width,offset:1)
                            case .library:
                                libraryRows
                                recentStrip(geo.size.width)
                            case .search: EmptyView()
                            }
                        }.padding(.bottom,156)
                    }.id(tab)
                }
                VStack(spacing:8) {
                    mini
                    tabs
                }
                .padding(.horizontal,20).padding(.bottom,4).offset(y:min(16,geo.safeAreaInsets.bottom*0.52))
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .buttonStyle(.plain)
        .onAppear { browser.prepareDiscovery() }
        .onChange(of:browser.ready) { _,ready in
            if ready, let pendingSearch { browser.search(pendingSearch); self.pendingSearch = nil }
        }
        .sheet(item:$chart) { list in
            HitsView(browser:browser,list:list) { songs,index in
                chart = nil
                start(songs,index)
            }
        }
        .sheet(isPresented:$history) {
            NavigationStack {
                List {
                    if browser.listening.plays.isEmpty && recent.isEmpty {
                        Text("Songs appear here after playback starts.").foregroundStyle(.secondary)
                    }
                    ForEach(browser.listening.plays) { play in
                        Button {
                            history=false
                            if let i = recent.firstIndex(of:play.song) { start(recent,i) }
                            else { start([play.song]) }
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                SongRow(song:play.song)
                                Text(play.date.formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary).padding(.leading,62)
                            }
                        }
                    }
                    let earlier = recent.filter { song in !browser.listening.plays.contains { $0.song == song } }
                    if !earlier.isEmpty {
                        Section("Earlier") {
                            ForEach(earlier) { song in
                                Button { history=false; start(recent,recent.firstIndex(of:song) ?? 0) } label: { SongRow(song:song) }
                            }
                        }
                    }
                }.navigationTitle("Play History").toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("Clear",role:.destructive) { confirmClear=true }.disabled(recent.isEmpty)
                    }
                    ToolbarItem(placement:.confirmationAction) { Button("Done") { history=false } }
                }
                .confirmationDialog("Clear your listening history on this iPhone?",isPresented:$confirmClear,titleVisibility:.visible) {
                    Button("Clear history",role:.destructive) { browser.clearHistory() }
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Text(tab.rawValue).font(.system(size:34,weight:.bold))
            Spacer()
            Button { browser.showStudio = true } label: {
                Image(systemName:"slider.horizontal.3").frame(width:44,height:44)
            }.accessibilityLabel("Settings")
            Button { browser.showGoogle = true } label: {
                Label("Sync",systemImage:"arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.semibold)).frame(minHeight:44)
            }.accessibilityLabel("Google sign-in and playlist sync")
        }.padding(.horizontal,20)
    }

    private func section(_ title:String) -> some View {
        Text(title).font(.system(size:17,weight:.semibold)).padding(.leading,20).padding(.bottom,13)
    }

    private func features(_ width:CGFloat,new:Bool = false) -> some View {
        let w = min(320,width * 0.567)
        return ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:12) {
                ForEach(0..<3) { i in
                    Button {
                        if i==0 && !new && !essentials.isEmpty { start(essentials) }
                        else { find(i == 1 ? "2026 Megamix DJ Mix" : i == 2 ? "Persian acoustic hits" : new ? "New music releases" : "Javid Sharif Reza Malekzadeh") }
                    } label: {
                        FeatureArt(index:i,caption:caption,fresh:new)
                            .frame(width:w,height:w*4/3)
                    }
                }
            }.scrollTargetLayout()
        }.contentMargins(.horizontal,20,for:.scrollContent).scrollTargetBehavior(.viewAligned).padding(.bottom,31)
    }

    @ViewBuilder private func recentStrip(_ width:CGFloat) -> some View {
        if recent.isEmpty {
            strip("Quick Picks",mixes,width,offset:0)
        } else {
            Button { history=true } label: {
                HStack(spacing:6) {
                    Text("Recently Played").font(.system(size:17,weight:.semibold))
                    Image(systemName:"chevron.right").font(.system(size:13,weight:.bold)).foregroundStyle(.secondary)
                }.padding(.leading,20).padding(.bottom,13)
            }
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:12) {
                    ForEach(recent.prefix(15)) { song in
                        Button { start(recent,recent.firstIndex(of:song) ?? 0) } label: {
                            VStack(alignment:.leading,spacing:3) {
                                cover(song,min(190,width*0.369)).padding(.bottom,4)
                                Text(song.title)
                                Text(song.artist).foregroundStyle(.secondary)
                            }.font(.system(size:12)).lineLimit(1).frame(width:min(190,width*0.369),alignment:.leading)
                        }.contextMenu {
                            FeedbackButtons(browser:browser,song:song)
                            Button("Add to playlist") { browser.playlists(song) }
                        }
                    }
                    ForEach(library.lists.filter { list in list.songs.contains { recent.contains($0) } }) { list in
                        Button { browser.openPlaylist(list.id) } label: {
                            VStack(alignment:.leading,spacing:3) {
                                MixArt(name:list.name,index:1).frame(width:min(190,width*0.369),height:min(190,width*0.369)).padding(.bottom,4)
                                Text(list.name)
                                Text("Playlist").foregroundStyle(.secondary)
                            }.font(.system(size:12)).lineLimit(1).frame(width:min(190,width*0.369),alignment:.leading)
                        }
                    }
                }.padding(.horizontal,20)
            }.padding(.bottom,32)
        }
    }

    private func suggestedStrip(_ width:CGFloat) -> some View {
        let w = min(190,width*0.369)
        return VStack(alignment:.leading,spacing:0) {
            section("Recommended for You")
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:12) {
                    ForEach(browser.suggestions) { song in
                        Button { start([song]) } label: {
                            VStack(alignment:.leading,spacing:3) {
                                cover(song,w).padding(.bottom,4)
                                Text(song.title)
                                Text(song.artist).foregroundStyle(.secondary)
                            }.font(.system(size:12)).lineLimit(1).frame(width:w,alignment:.leading)
                        }.contextMenu {
                            FeedbackButtons(browser:browser,song:song)
                            Button("Add to playlist") { browser.playlists(song) }
                            if browser.selected != nil {
                                Button("Play next") { browser.enqueue(song,next:true) }
                            }
                        }
                    }
                }.padding(.horizontal,20)
            }
        }.padding(.bottom,32)
    }

    private func strip(_ title:String,_ names:[String],_ width:CGFloat,offset:Int) -> some View {
        let w = min(190,width*0.369)
        return VStack(alignment:.leading,spacing:0) {
            section(title)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(alignment:.top,spacing:12) {
                    ForEach(names.indices,id:\.self) { i in
                        Button {
                            if offset == 2 || (offset == 3 && i < 2) {
                                chart = HitList(name:names[i])
                            } else { find(names[i]) }
                        } label: {
                            VStack(alignment:.leading,spacing:3) {
                                MixArt(name:names[i],index:(i+offset)%6)
                                    .frame(width:w,height:w).padding(.bottom,4)
                                Text(names[i]).lineLimit(1)
                                Text(offset == 3 ? "Station" : "Mix").foregroundStyle(.secondary)
                            }.font(.system(size:12)).frame(width:w,alignment:.leading)
                        }
                    }
                }.padding(.horizontal,20)
            }
        }.padding(.bottom,32)
    }

    private var libraryRows: some View {
        VStack(spacing:0) {
            Button { browser.showDownloads=true } label: {
                Label("Downloads",systemImage:"arrow.down.circle").frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,14).contentShape(Rectangle())
            }
            Divider()
            Button { hybrid=true } label: {
                Label("YouTube Music interface",systemImage:"music.note").frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,14).contentShape(Rectangle())
            }
            Divider()
            Button { browser.showGoogle=true } label: {
                Label("YouTube sync",systemImage:"arrow.triangle.2.circlepath").frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,14).contentShape(Rectangle())
            }
            Divider()
            Button { browser.playlists() } label: {
                Label("Playlists",systemImage:"music.note.list").frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,14).contentShape(Rectangle())
            }
            Divider()
            Button { history=true } label: {
                Label("Play History",systemImage:"clock.arrow.circlepath").frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,14).contentShape(Rectangle())
            }
            Divider()
            Button { browser.showQueue=true } label: {
                Label("Up Next",systemImage:"list.bullet").frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,14).contentShape(Rectangle())
            }.disabled(browser.queue.isEmpty)
            ForEach(library.lists) { list in
                Divider()
                Button { browser.openPlaylist(list.id) } label: {
                    HStack {
                        Text(list.name).lineLimit(1)
                        Spacer()
                        Text(String(list.songs.count)).foregroundStyle(.secondary)
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical,15).contentShape(Rectangle())
                }.accessibilityIdentifier("playlist-" + list.id.uuidString)
            }
        }.padding(.horizontal,20).padding(.bottom,22)
    }

    private func cover(_ song:Browser.Song,_ size:CGFloat) -> some View {
        CachedCover(url:URL(string:song.artwork)) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else { Image(systemName:"music.note").frame(width:size,height:size).background(.white.opacity(0.13)) }
        }.frame(width:size,height:size).clipShape(RoundedRectangle(cornerRadius:7))
    }

    private var mini: some View {
        HStack(spacing:10) {
            Button {
                if browser.selected != nil { browser.expanded=true }
                else if browser.ready { browser.startRadio() }
            } label: {
                HStack(spacing:9) {
                    if let song = browser.selected ?? recent.first { cover(song,30) }
                    else { Image(systemName:"music.note").frame(width:30,height:30).background(.black.opacity(0.7),in:RoundedRectangle(cornerRadius:6)) }
                    VStack(alignment:.leading,spacing:1) {
                        Text(browser.selected?.title ?? "Play Discovery").font(.system(size:13,weight:.semibold))
                        if let song = browser.selected { Text(song.artist).font(.system(size:12)) }
                    }.lineLimit(1)
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }
            if let song = browser.selected {
                MiniControls(browser:browser,song:song)
            } else {
                Button { if browser.ready { browser.startRadio() } } label: {
                    Image(systemName:"play.fill").frame(width:44,height:44)
                }.accessibilityLabel("Start radio")
            }
        }.font(.system(size:18)).padding(.horizontal,17).frame(height:48).floatingCapsule()
    }

    private var tabs: some View {
        HStack(spacing:0) {
            ForEach(MusicTab.allCases,id:\.self) { item in
                Button { tab=item } label: {
                    VStack(spacing:2) {
                        Group {
                            if item == .library {
                                ZStack {
                                    RoundedRectangle(cornerRadius:3).fill(.white).frame(width:14,height:2).offset(y:-11)
                                    RoundedRectangle(cornerRadius:3).fill(.white).frame(width:18,height:2).offset(y:-8)
                                    Image(systemName:"music.note").font(.system(size:13,weight:.bold)).foregroundStyle(.black.opacity(0.65)).frame(width:20,height:17).background(.white,in:RoundedRectangle(cornerRadius:4)).offset(y:3)
                                }
                            } else { Image(systemName:item.symbol).font(.system(size:22,weight:.semibold)) }
                        }.frame(height:25)
                        Text(item.rawValue).font(.system(size:10,weight:.medium))
                    }.frame(maxWidth:.infinity).frame(height:54)
                    .foregroundStyle(tab == item ? Color(red:0.06,green:0.68,blue:1) : .white)
                    .background(tab == item ? Color.white.opacity(0.15) : Color.clear,in:Capsule())
                    .contentShape(Rectangle())
                }.accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }.padding(4).floatingCapsule()
    }
}

private struct FeatureArt: View {
    let index: Int
    let caption: String
    let fresh: Bool
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                if index == 1 {
                    LinearGradient(colors:[.cyan,.blue,.indigo,.black],startPoint:.topLeading,endPoint:.bottomTrailing)
                    Canvas { ctx,size in
                        for i in 1...58 {
                            let radius = CGFloat(i)*4.7
                            let rect = CGRect(x:w*0.49-radius,y:h*0.52-radius,width:radius*2,height:radius*2)
                            let angle = Double(i)*0.37
                            ctx.stroke(Path(ellipseIn:rect),with:.color(Color(red:0.03,green:0.02,blue:0.26).opacity(0.52+0.44*sin(angle))),lineWidth:3.3+2.6*cos(angle))
                        }
                    }.blur(radius:1.2)
                } else {
                    LinearGradient(colors:index == 0 ? [Color(red:0.25,green:0.03,blue:0.48),.indigo,.purple,.black] : [.orange,.red,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing)
                    Ellipse().fill(index==0 ? Color(red:1,green:0.42,blue:0.55) : Color.yellow)
                        .frame(width:w*1.12,height:h*0.65).rotationEffect(.degrees(-31)).blur(radius:w*0.12).offset(x:w*0.28,y:-h*0.11)
                    Ellipse().fill(LinearGradient(colors:index==0 ? [Color(red:0.19,green:0,blue:0.97),Color(red:0.41,green:0,blue:1),Color(red:0.85,green:0,blue:1)] : [.red,.pink],startPoint:.top,endPoint:.bottom))
                        .frame(width:w*0.86,height:h*1.16).rotationEffect(.degrees(-31)).blur(radius:w*0.045).offset(x:-w*0.32,y:h*0.21)
                }
                LinearGradient(colors:[.clear,.clear,Color(red:0.11,green:0.10,blue:0.25).opacity(0.67)],startPoint:.top,endPoint:.bottom)
                Text(index == 1 ? "Megamix" : index == 2 ? "Acoustic\nSessions" : fresh ? "New\nReleases" : "Your\nEssentials")
                    .font(.system(size:w*(index == 1 ? 0.272 : 0.19),weight:.bold))
                    .fontWidth(index == 1 ? .compressed : .standard).tracking(-1.3)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
                    .foregroundStyle(index == 1 ? Color(red:0.6,green:0.89,blue:1) : .white)
                    .frame(width:w*0.95).offset(y:-h*0.01)
                VStack(alignment:.leading,spacing:4) {
                    HStack { Spacer(); Label("U_player",systemImage:"waveform").font(.system(size:14,weight:.heavy)) }
                    Spacer()
                    Text(index == 0 && !fresh ? "Made for You" : "We Recommend").foregroundStyle(.white.opacity(0.78))
                    if index == 0 && !fresh {
                        Text(caption).lineLimit(3).lineSpacing(3)
                    } else {
                        Text(index == 1 ? "2026 Megamix\n(DJ Mix)" : index == 2 ? "Acoustic Sessions" : "New music releases").bold().lineSpacing(3)
                        Text("Various Artists")
                    }
                }.font(.system(size:12)).padding(.horizontal,16).padding(.bottom,17).padding(.top,9).frame(width:w,height:h)
            }.frame(width:w,height:h).clipShape(RoundedRectangle(cornerRadius:15))
                .overlay(RoundedRectangle(cornerRadius:15).stroke(.white.opacity(0.18),lineWidth:0.5))
        }
    }
}

private struct MixArt: View {
    let name:String
    let index:Int
    private let colors:[[Color]] = [[.yellow,.orange,.black],[.indigo,.yellow,.brown],[.orange,.pink,.red],[.orange,.red,.pink],[.purple,.indigo,.teal],[.green,.teal,.black]]
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                LinearGradient(colors:colors[index],startPoint:.topLeading,endPoint:.bottomTrailing)
                ForEach(0..<6) { i in
                    RoundedRectangle(cornerRadius:20).fill(.white.opacity(0.09))
                        .frame(width:w*0.78,height:w*0.78).rotationEffect(.degrees(38))
                        .offset(x:w*(CGFloat(i)*0.18-0.8),y:w*0.22)
                }
                Text(name).font(.system(size:w*0.135,weight:.bold)).lineLimit(3)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(12)
                Image(systemName:"waveform").font(.system(size:24,weight:.bold)).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing).padding(12)
            }.frame(width:w,height:w).clipShape(RoundedRectangle(cornerRadius:7))
        }
    }
}

struct HitList: Identifiable {
    let name:String
    var id:String { name }
    var terms:[String] {
        let year = Calendar.current.component(.year,from:Date())
        let since = Date().addingTimeInterval(-90*86400).formatted(.iso8601.year().month().day())
        let topics:[String]
        if name.contains("Afghan") {
            topics = ["Afghan new song official","آهنگ جدید افغانی","Pashto new song Afghanistan"]
        } else if name.contains("Persian") {
            topics = ["Persian pop official music","آهنگ جدید ایرانی","Farsi new song"]
        } else if name.contains("dance") {
            topics = ["dance electronic official music","EDM new single"]
        } else {
            topics = ["global pop official music video","new international pop single"]
        }
        return topics.enumerated().map { $0.offset == 0 ? "\($0.element) after:\(since)" : "\($0.element) \(year)" }
    }

    static func rank(_ songs:[Browser.Song]) -> [Browser.Song] {
        func score(_ song:Browser.Song) -> Double {
            let days = Double(song.ageDays ?? 90)
            return Double(song.views ?? 0) / (days + 2) * exp(-days / 45)
        }
        var seen = Set<String>()
        return songs.filter { song in
            guard let age = song.ageDays, (0...90).contains(age), (song.views ?? 0) > 0,
                  (60...600).contains(song.lengthSeconds ?? 180) else { return false }
            return song.title.range(of:#"(?i)\b(reaction|compilation|playlist|nonstop|podcast|interview|mashup|shorts|full album|news)\b|گلچین|مصاحبه"#,options:.regularExpression) == nil
        }.sorted { score($0) > score($1) }.filter { seen.insert($0.id).inserted && seen.insert(DiscoveryTaste.identity($0)).inserted }
    }
}

private struct HitsView: View {
    @ObservedObject var browser:Browser
    let list:HitList
    let play:([Browser.Song],Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var songs:[Browser.Song] = []
    @State private var loading = true
    @State private var retry = 0

    var body:some View {
        NavigationStack {
            List {
                Text("YouTube uploads from the past 90 days, ranked by average daily views and freshness.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if loading {
                    ProgressView("Checking recent uploads…")
                } else if songs.isEmpty {
                    ContentUnavailableView("No ranked songs found",systemImage:"music.note",
                        description:Text(browser.charts.url?.host?.hasPrefix("consent.") == true
                            ? "Complete YouTube consent in Search and try again."
                            : "Couldn’t find recent songs with view counts. Try refreshing."))
                }
                ForEach(Array(songs.enumerated()),id:\.element.id) { index,song in
                    Button { play(songs,index) } label: {
                        HStack {
                            Text("\(index+1)").monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment:.leading,spacing:4) {
                                SongRow(song:song)
                                Text("\((song.views ?? 0).formatted(.number.notation(.compactName))) views · " +
                                     (song.ageDays == 0 ? "Today" : "About \(song.ageDays ?? 0)d ago"))
                                    .font(.caption).foregroundStyle(.secondary).padding(.leading,62)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .navigationTitle(list.name)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement:.primaryAction) {
                    Button("Refresh",systemImage:"arrow.clockwise") { retry += 1 }.disabled(loading)
                }
            }
        }
        .task(id:"\(browser.ready)-\(retry)") {
            guard browser.ready else { return }
            loading = true
            defer { loading = false }
            guard let url = Bundle.main.url(forResource:"Search",withExtension:"js"),
                  let source = try? String(contentsOf:url,encoding:.utf8) else { return }
            var candidates:[Browser.Song] = []
            for term in list.terms {
                guard !Task.isCancelled else { return }
                candidates += await browser.catalogSongs(term,on:browser.charts,source:source)
                guard !Task.isCancelled else { return }
                if browser.charts.url?.host?.hasPrefix("consent.") == true { break }
            }
            songs = HitList.rank(candidates.filter { browser.discovery.taste.allowed($0) })
        }
    }
}
