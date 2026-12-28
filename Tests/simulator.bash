#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
device=${1:?Pass an available iPhone simulator UDID}
work=$(mktemp -d)
echo "Test project: $work"
cp -R App project.yml Tests/Simulator Tests/Interface "$work/"
cd "$work"
sed -i '' 's/com.jawedhakimi.UPlayerResearch/com.example.UPlayerReviewTests/' project.yml
# Seed silent audio only inside the temporary test app's private container.
python3 - <<'PYTHON'
from pathlib import Path
p = Path('App/Player.swift')
s = p.read_text().replace('struct PlayerApp: App {', r'''struct PlayerApp: App {
    init() {
        guard CommandLine.arguments.contains("-fixtures") else { return }
        UserDefaults.standard.set(true,forKey:"useMusicSite")
        UserDefaults.standard.removeObject(forKey:ListeningSession.key)
        UserDefaults.standard.removeObject(forKey:"likedTracks")
        let folder = URL.documentsDirectory.appendingPathComponent("Music")
        try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try! FileManager.default.createDirectory(at:URL.applicationSupportDirectory,withIntermediateDirectories:true)
        let tracks = (1...3).map { AudioSource(song:.init(id:"local-test-\($0)",title:"Silent fixture \($0)",artist:"Review"),filename:"silent.wav") }
        let audio = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:audio,frameCapacity:16000*90)!
        buffer.frameLength = buffer.frameCapacity
        memset(buffer.floatChannelData![0],0,Int(buffer.frameLength)*4)
        let file = try! AVAudioFile(forWriting:folder.appendingPathComponent("silent.wav"),settings:audio.settings)
        try! file.write(from:buffer)
        try! JSONEncoder().encode(tracks).write(to:URL.applicationSupportDirectory.appendingPathComponent("offline-library.json"))
    }''')
p.write_text(s)
PYTHON
cat >> project.yml <<'YAML'
  PlayerTests:
    type: bundle.unit-test
    platform: iOS
    deploymentTarget: "17.0"
    sources: [Simulator]
    dependencies:
      - target: U_player
    settings:
      GENERATE_INFOPLIST_FILE: YES
      PRODUCT_BUNDLE_IDENTIFIER: com.example.UPlayerReviewTests.unit
  InterfaceTests:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "17.0"
    sources: [Interface]
    dependencies:
      - target: U_player
    settings:
      GENERATE_INFOPLIST_FILE: YES
      PRODUCT_BUNDLE_IDENTIFIER: com.example.UPlayerReviewTests.interface
schemes:
  Review:
    build:
      targets:
        U_player: all
    test:
      targets: [PlayerTests, InterfaceTests]
YAML
xcodegen generate
xcodebuild -project U_player.xcodeproj -scheme Review -destination "id=$device" -parallel-testing-enabled NO -derivedDataPath "${TMPDIR:-/tmp}/UPlayerReviewDerived" test
