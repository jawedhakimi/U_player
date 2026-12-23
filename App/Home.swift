import SwiftUI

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
    @State private var tab = MusicTab.home
    @State private var query = ""
    @State private var editing = false
    @State private var initialsInput = ""
    @AppStorage("profileInitials") private var initials = "JH"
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
                                section("Top Picks for You")
                                features(geo.size.width)
                                recentStrip(geo.size.width)
                                strip("Stations for You",stations,geo.size.width,offset:3)
                            case .new:
                                section("New Music")
                                features(geo.size.width,new:true)
                                strip("Fresh Releases",["New Afghan hits","New Persian pop","New global hits","New dance music"],geo.size.width,offset:2)
                            case .radio:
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
        .onChange(of:browser.ready) { _,ready in
            if ready, let pendingSearch { browser.search(pendingSearch); self.pendingSearch = nil }
        }
        .alert("Profile initials",isPresented:$editing) {
            TextField("Initials",text:$initialsInput)
            Button("Save") {
                let value = initialsInput.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
                if !value.isEmpty { initials = String(value.prefix(2)) }
            }
            Button("Cancel",role:.cancel) {}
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
            Button { initialsInput=initials; editing=true } label: {
                Text(initials).font(.system(size:17,weight:.bold))
                    .frame(width:38,height:38)
                    .background(LinearGradient(colors:[Color(red:0.36,green:0.34,blue:0.44),Color(red:0.17,green:0.13,blue:0.28)],startPoint:.top,endPoint:.bottom),in:Circle())
                    .padding(3).background(Color(white:0.13),in:Circle()).overlay(Circle().stroke(.white.opacity(0.12)))
            }.accessibilityLabel("Edit profile initials")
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
                            Button("Add to playlist") { browser.playlists(song) }
                        }
                    }
                    ForEach(library.lists.filter { list in list.songs.contains { recent.contains($0) } }) { list in
                        Button { start(list.songs) } label: {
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

    private func strip(_ title:String,_ names:[String],_ width:CGFloat,offset:Int) -> some View {
        let w = min(190,width*0.369)
        return VStack(alignment:.leading,spacing:0) {
            section(title)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(alignment:.top,spacing:12) {
                    ForEach(names.indices,id:\.self) { i in
                        Button { find(names[i]) } label: {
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
            Button { browser.showGoogle=true } label: {
                Label("YouTube sync",systemImage:"arrow.triangle.2.circlepath").frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.vertical,14)
            Divider()
            Button { browser.playlists() } label: {
                Label("Playlists",systemImage:"music.note.list").frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.vertical,14)
            Divider()
            Button { history=true } label: {
                Label("Play History",systemImage:"clock.arrow.circlepath").frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.vertical,14)
            Divider()
            Button { browser.showQueue=true } label: {
                Label("Up Next",systemImage:"list.bullet").frame(maxWidth:.infinity,alignment:.leading)
            }.disabled(browser.queue.isEmpty).padding(.vertical,14)
            ForEach(library.lists) { list in
                Divider()
                Button {
                    if list.songs.isEmpty { browser.playlists() } else { start(list.songs) }
                } label: {
                    HStack { Text(list.name); Spacer(); Text("\(list.songs.count)").foregroundStyle(.secondary) }
                }.padding(.vertical,14)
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
                else if !recent.isEmpty { start(recent) } else { tab = .search }
            } label: {
                HStack(spacing:9) {
                    if let song = browser.selected ?? recent.first { cover(song,30) }
                    else { Image(systemName:"music.note").frame(width:30,height:30).background(.black.opacity(0.7),in:RoundedRectangle(cornerRadius:6)) }
                    VStack(alignment:.leading,spacing:1) {
                        Text(browser.selected?.title ?? recent.first?.title ?? "Not Playing").font(.system(size:13,weight:.semibold))
                        if let song = browser.selected ?? recent.first { Text(song.artist).font(.system(size:12)) }
                    }.lineLimit(1)
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }
            Button {
                if browser.selected != nil { browser.control("toggle") }
                else if !recent.isEmpty { start(recent) } else { tab = .search }
            } label: { Image(systemName:browser.showPause ? "pause.fill":"play.fill").frame(width:34,height:44) }
            Button { browser.step(1) } label: { Image(systemName:"forward.fill").frame(width:36,height:44) }
                .disabled(!browser.canAdvance).accessibilityLabel("Next track")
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
