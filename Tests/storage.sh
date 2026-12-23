#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{
  echo 'import Foundation'
  echo 'import Combine'
  echo 'enum Browser {'
  sed -n '/^    struct Song: /,/^    }$/p' App/Player.swift
  echo '}'
  sed -n '/^struct LocalPlaylist/,/^struct LibrarySheet/{ /^struct LibrarySheet/!p; }' App/Library.swift
  cat <<'SWIFT'
let path = URL(fileURLWithPath:CommandLine.arguments[1])
let empty = LocalLibrary(file:path)
precondition(!empty.loadFailed)
empty.lists = [LocalPlaylist(name:"Test")]
let loaded = LocalLibrary(file:path)
precondition(loaded.lists.first?.name == "Test")
let broken = Data("{incomplete".utf8)
try broken.write(to:path)
let protected = LocalLibrary(file:path)
precondition(protected.loadFailed && !protected.failure.isEmpty)
protected.lists = [LocalPlaylist(name:"Replacement")]
let after = try Data(contentsOf:path)
precondition(after == broken)
print("Passed first run, persistence and unreadable-playlist overwrite protection")
SWIFT
} > "$work/check.swift"
swift -swift-version 6 -module-cache-path "$work/modules" "$work/check.swift" "$work/library.json"
