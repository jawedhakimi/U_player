#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{
  echo 'import Foundation'
  echo 'enum Browser {'
  sed -n '/^    struct Song: /,/^    }$/p' App/Player.swift
  echo '}'
  sed -n '/^enum YouTubeMix/,$p' App/Discovery.swift
  cat <<'SWIFT'
let seed = "dQw4w9WgXcQ"
let row = #"{"playlistPanelVideoRenderer":{"videoId":"abcdefghijk","title":{"simpleText":"Next"},"shortBylineText":{"runs":[{"text":"Artist"}]},"lengthText":{"simpleText":"3:15"}}}"#
let html = "ytInitialData = {\"contents\":{\"twoColumnWatchNextResults\":{\"playlist\":{\"playlist\":{\"contents\":[\(row),\(row)]}}}}};</script>"
let songs = YouTubeMix.parse(Data(html.utf8),seed:seed)
precondition(songs.count == 1 && songs.first?.lengthSeconds == 195)
precondition(YouTubeMix.parse(Data(html.utf8),seed:"abcdefghijk").isEmpty)
precondition(YouTubeMix.parse(Data(),seed:seed).isEmpty)
if CommandLine.arguments.count > 1 {
    let tracks = YouTubeMix.parse(try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])),seed:seed)
    print("Sample Mix tracks excluding seed:",tracks.count)
    precondition(!tracks.isEmpty && !tracks.contains { $0.id == seed })
}
print("Passed YouTube Mix extraction and fallback checks")
SWIFT
} > "$work/check.swift"
swift -module-cache-path "$work/modules" "$work/check.swift" "$@"
