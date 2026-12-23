#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{
  echo 'import Foundation'
  echo 'enum Browser {'
  sed -n '/^    struct Song: /,/^    }$/p' App/Player.swift
  echo '}'
  sed -n '/^struct LocalPlaylist/,/^@MainActor/{ /^@MainActor/!p; }' App/Library.swift
  cat <<'SWIFT'
let a = Browser.Song(id:"abcdefghijk",title:"A",artist:"Artist")
let b = Browser.Song(id:"lmnopqrstuv",title:"B",artist:"Artist")
let playlist = LocalPlaylist(name:"Test",songs:[b,a])
let file = URL(fileURLWithPath:CommandLine.arguments[1])
try JSONEncoder().encode([playlist]).write(to:file,options:.atomic)
let saved = try JSONDecoder().decode([LocalPlaylist].self,from:Data(contentsOf:file))
precondition(saved.first?.songs == [b,a] && saved.first?.id == playlist.id)
var cache = SongCache()
for i in 0...20 { cache.save([a],for:"Query \(i)") }
cache.save([b],for:"QUERY 20")
let decoded = try JSONDecoder().decode(SongCache.self,from:JSONEncoder().encode(cache))
precondition(decoded.lookup("query 20") == [b] && decoded.lookup("Query 0").isEmpty)
let link = YouTubeSource(id:"PLtest",channel:"channel",title:"Imported")
var linked = LocalPlaylist(name:link.title)
linked.merge(link,tracks:[a,a,b])
precondition(linked.songs == [a,b])
let local = Browser.Song(id:"local123456",title:"A, \"song\"",artist:"=Example")
linked.add(local)
linked.remove(IndexSet(integer:0))
linked.merge(link,tracks:[a,b,local])
precondition(linked.songs == [b,local])
let copy = try JSONDecoder().decode(LocalPlaylist.self,from:JSONEncoder().encode(linked))
precondition(copy.source?.local == [local.id] && copy.source?.hidden == [a.id])
linked.merge(link,tracks:[a])
precondition(linked.songs == [local])
linked.add(a)
linked.merge(link,tracks:[a,b])
precondition(linked.songs == [a,b,local])
linked.name = "Local name"
linked.songs.reverse()
linked.source?.customOrder = true
linked.merge(link,tracks:[a,b])
precondition(linked.songs == [local,b,a] && linked.name == "Local name")
precondition(linked.csv.contains("\"A, \"\"song\"\"\",\"'=Example\""))
precondition(linked.csv.contains("https://music.youtube.com/watch?v=local123456"))
let legacy = Data(#"{"id":"01234567-1234-1234-1234-123456789012","name":"Old","songs":[]}"#.utf8)
let old = try JSONDecoder().decode(LocalPlaylist.self,from:legacy)
precondition(old.source == nil)
print("Passed legacy playlists, one-way merge, duplicate handling, local edits, CSV escaping and video links")
var history = ListeningHistory()
history.record(a)
history.record(a)
let restored = try JSONDecoder().decode(ListeningHistory.self,from:JSONEncoder().encode(history))
precondition(restored.plays.count == 2 && restored.plays[0].id != restored.plays[1].id)
let seed = Browser.Song(id:"c1234567890",title:"Test",artist:"Artist")
let other = Browser.Song(id:"d1234567890",title:"Other",artist:"Another")
let picks = restored.recommendations(for:seed,queue:[seed,b],related:[a,b,other,other],saved:[a,b],cached:[other],recent:[a],favorites:[])
precondition(picks == [other,a])
let match = restored.recommendations(for:seed,queue:[seed],related:[other,b],saved:[],cached:[],recent:[],favorites:[])
precondition(match.first == b)
var signals = ListeningHistory()
let alt = Browser.Song(id:"z1234567890",title:"Fresh Track",artist:"Elsewhere")
let again = Browser.Song(id:"x1234567890",title:"New Track",artist:"Artist")
let varied = signals.recommendations(for:seed,queue:[],related:[b,again,alt],saved:[],cached:[],recent:[],favorites:[])
precondition(varied[0] == b && varied[1] == alt)
signals.record(alt)
signals.feedback(seconds:3,skipped:true,completed:false)
signals.record(other)
signals.feedback(seconds:70,skipped:false,completed:true)
let preferred = signals.recommendations(for:seed,queue:[],related:[alt,other],saved:[],cached:[],recent:[],favorites:[])
precondition(preferred[0] == other)
let custom = signals.recommendations(for:seed,queue:[b],related:[],saved:[a,again],cached:[],recent:[],favorites:[],neighbors:[again.id])
precondition(custom[0] == again)
let oldHistory = Data(#"{"plays":[{"id":"01234567-1234-1234-1234-123456789012","song":{"id":"a","title":"A","artist":"An artist"},"date":0}]}"#.utf8)
let legacyHistory = try JSONDecoder().decode(ListeningHistory.self,from:oldHistory)
precondition(legacyHistory.plays.first?.seconds == nil)
print("Passed artist variety, skip feedback, playlist context and old history decoding")
for _ in 0..<501 { history.record(b) }
precondition(history.plays.count == 500)
print("Passed repeat history, history cap, ranking, deduplication and queue exclusion")
print("Passed playlist persistence, track order, cache lookup and eviction")
SWIFT
} > "$work/check.swift"
swift -module-cache-path "$work/modules" "$work/check.swift" "$work/list.json"
