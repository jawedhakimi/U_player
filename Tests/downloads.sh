#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
python3 - "$work/sample.wav" <<'PY'
import sys,wave
with wave.open(sys.argv[1],"wb") as w:
    w.setparams((1,2,44100,44100,"NONE",""))
    w.writeframes(bytes(88200))
PY
{
  echo 'import Foundation'
  echo 'import AVFoundation'
  echo 'import Combine'
  echo 'enum Browser {'
  sed -n '/^    struct Song: /,/^    }$/p' App/Player.swift
  echo '}'
  sed -n '/^struct LocalPlaylist/,/^struct LibrarySheet/{ /^struct LibrarySheet/!p; }' App/Library.swift
  sed -n '/^struct AudioSource/,/^struct DownloadsView/{ /^struct DownloadsView/!p; }' App/Downloads.swift | sed 's/UserDefaults.standard/UserDefaults(suiteName:CommandLine.arguments[1].components(separatedBy:"\/").last!)!/g;s/URL.documentsDirectory/URL(fileURLWithPath:CommandLine.arguments[1])/g;s/URL.applicationSupportDirectory/URL(fileURLWithPath:CommandLine.arguments[1])/g'
  cat <<'SWIFT'
let root = URL(fileURLWithPath:CommandLine.arguments[1])
let store = Downloads()
let song = Browser.Song(id:"abcdefghijk",title:"../My: Song",artist:"Artist")
let file = root.appendingPathComponent("sample.wav")
precondition(AudioSource.direct("http://example.org/song.mp3")==nil)
precondition(AudioSource.direct("https://music.youtube.com/watch?v=abcdefghijk")==nil)
precondition(AudioSource.direct("https://example.org/song.m4a?q=1") != nil)
let direct = AudioSource.direct("https://example.org/download?id=123")!
let response = URLResponse(url:direct,mimeType:"audio/mp4",expectedContentLength:500,textEncodingName:nil)
precondition(AudioSource.audioExtension(response,link:direct) == "m4a")
precondition(AudioSource.audioExtension(URLResponse(url:direct,mimeType:"text/html",expectedContentLength:500,textEncodingName:nil),link:direct) == nil)
await store.importFile(file,song:song)
guard let saved = store.file(song) else { fatalError(store.message) }
precondition(saved.deletingLastPathComponent().standardizedFileURL.path == Downloads.folder.standardizedFileURL.path)
let length = try await AVURLAsset(url:saved).load(.duration)
precondition(abs(length.seconds-1)<0.05)
await store.importFile(file,song:song)
precondition(store.available.count == 1)
let restored = Downloads()
precondition(restored.file(song)==saved && restored.savedIDs.contains(song.id))
let moved = root.appendingPathComponent("moved.wav")
try FileManager.default.moveItem(at:saved,to:moved)
restored.refreshFiles()
precondition(restored.savedIDs.isEmpty)
try FileManager.default.moveItem(at:moved,to:saved)
restored.refreshFiles()
precondition(restored.savedIDs.contains(song.id))
let bad = root.appendingPathComponent("bad.mp3")
try Data("not music".utf8).write(to:bad)
await restored.importFile(bad,song:Browser.Song(id:"bad",title:"Bad",artist:"X"))
precondition(restored.available.count == 1)
restored.remove(restored.entries[0])
precondition(Downloads().available.isEmpty && !FileManager.default.fileExists(atPath:saved.path))
precondition(FileManager.default.fileExists(atPath:file.path))
restored.register(song,link:URL(string:"https://example.org/song.wav")!,now:false)
let list = LocalPlaylist(name:"Test",songs:[song])
let likes = try JSONEncoder().encode([song.url.absoluteString])
precondition(restored.eligible([list],likes:likes).isEmpty)
restored.lists = [list.id.uuidString]
precondition(restored.eligible([list],likes:Data()) == [song.id])
precondition(restored.eligible([],likes:likes).isEmpty)
restored.automaticLikes = true
precondition(restored.eligible([],likes:likes) == [song.id])
precondition(restored.eligible([list],likes:likes).count == 1)
let missing = Browser.Song(id:"lmnopqrstuv",title:"Missing",artist:"X")
let other = Browser.Song(id:"98765432109",title:"Other",artist:"X")
let audio = URL(string:"https://example.org/song.wav")!
restored.resolve = { item in item == missing ? nil : audio }
restored.transfer = { request in
    let copy = root.appendingPathComponent(UUID().uuidString)
    try FileManager.default.copyItem(at:file,to:copy)
    return (copy,HTTPURLResponse(url:audio,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"audio/wav"])!)
}
restored.download([song,missing,other,song])
precondition(restored.pending.count == 3)
for _ in 0..<200 where !restored.pending.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
precondition(restored.pending.isEmpty && restored.available.count == 2)
precondition(restored.failures[missing.id] != nil && restored.file(other) != nil)
precondition(restored.entries.first(where:{$0.id == other.id})?.link == nil)
restored.download([song,other])
precondition(restored.pending.isEmpty)
precondition(restored.unavailable.contains(missing.id))
restored.resolve = { _ in throw URLError(.timedOut) }
restored.download([missing])
for _ in 0..<200 where !restored.pending.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
precondition(!restored.unavailable.contains(missing.id) && restored.failures[missing.id] != nil)
await restored.importFile(file,song:missing)
precondition(restored.savedIDs.contains(missing.id) && restored.failures[missing.id] == nil)
print("Passed unavailable source, retryable timeout and recovery by import")
let repeated = Array(repeating:restored.available[0],count:500)
let ids = restored.savedIDs
let start = Date()
for _ in 0..<10 { precondition(repeated.filter { $0.file(in:Downloads.folder) != nil }.count == 500) }
let mid = Date()
for _ in 0..<10 { precondition(repeated.filter { ids.contains($0.id) }.count == 500) }
print("5000 status lookups, ms: filesystem",Int(mid.timeIntervalSince(start)*1000),"cached",Date().timeIntervalSince(mid)*1000)
print("Passed manual playlist download, duplicate, unavailable source, temporary URL and saved-file checks")
print("Passed favorite and playlist selection, direct-link validation, audio import, duration, persistence, duplicate protection, invalid file and deletion")
SWIFT
} > "$work/check.swift"
swift -swift-version 6 -module-cache-path "$work/modules" "$work/check.swift" "$work"
