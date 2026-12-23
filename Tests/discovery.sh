#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{
  echo 'import Foundation'
  echo 'enum Browser {'
  sed -n '/^    struct Song: /,/^    }$/p' App/Player.swift
  echo '}'
  sed -n '/^struct DiscoveryTaste/,/^struct DiscoveryState/{ /^struct DiscoveryState/!p; }' App/Discovery.swift
  sed -n '/^struct HitList:/,/^}$/p' App/Home.swift
  cat <<'SWIFT'
typealias Song = Browser.Song
let fresh = Song(id:"f",title:"Fresh",artist:"Singer",ageDays:2,views:30000)
let older = Song(id:"o",title:"Older",artist:"Singer",ageDays:60,views:100000)
let stale = Song(id:"s",title:"Stale",artist:"Singer",ageDays:110,views:10000000)
let unknown = Song(id:"u",title:"Unknown",artist:"Singer",ageDays:3)
precondition(HitList.rank([older,stale,unknown,fresh,fresh]) == [fresh,older])
precondition(HitList(name:"Persian Hits").terms.count == 3)
var taste = DiscoveryTaste()
let seed = Song(id:"1",title:"Artist - Track (Official Music Video)",artist:"ArtistVEVO")
taste.mark(seed)
precondition(!taste.unseen(Song(id:"2",title:"Track (Lyrics)",artist:"Artist - Topic")))
let known = (0..<5).map { Song(id:"a\($0)",title:"A\($0)",artist:"Familiar") }
let new = (0..<12).map { Song(id:"b\($0)",title:"B\($0)",artist:"Artist\($0)") }
let wild = (0..<3).map { Song(id:"c\($0)",title:"C\($0)",artist:"Outside") }
let mix = DiscoveryTaste.blend(new + known + wild,known:["familiar"],explore:Set(wild.map(\.id)),offset:0)
precondition(mix.count == 20 && Set(mix.map(\.id)).count == 20)
precondition(mix[0] == new[0] && mix[1] == known[0] && mix[3] == wild[0])
precondition(DiscoveryTaste.blend(wild,known:[],explore:[],offset:2).count == 3)
taste.blocked.insert("outside")
taste.dismissed.insert(DiscoveryTaste.identity(known[0]))
precondition(!taste.unseen(wild[1]) && !taste.allowed(known[0]) && taste.allowed(known[1]))
precondition(taste.upNext(related:[wild[1],seed,new[3],new[1],new[3]],fallback:[known[0],new[2]],excluding:[new[1]]) == [new[3],new[2]])
print("Passed discovery blend, YouTube priority, duplicate suppression and blocked feedback")
SWIFT
} > "$work/check.swift"
swift -module-cache-path "$work/modules" "$work/check.swift"
