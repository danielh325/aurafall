#!/bin/bash
# Run the portable parts of the iPhone client on macOS. No UIKit, simulator
# or app installation. The actual iOS build remains a separate release check.
set -euo pipefail
cd "$(dirname "$0")/.."
work=build/store/native
mkdir -p "$work"/{App,Tests,Shared}
cp iOS/App/{Audio,Continuity,PersonalWake,Captions,Narrator,Protocol,Mac,Direct,Vault,Ui,Training,Controls,Diary,Ear}.swift iOS/App/*.xcstrings Sources/Aurafall/{TalkOver,EchoCanceller,SpeechDetector}.swift "$work/App/"
ln -sfn ../../Assets build/store/Assets
cp iOS/Tests/*.swift "$work/Tests/"
cp iOS/Shared/*.xcstrings "$work/Shared/"
# Keep the real Codable state used by Ui, omitting only ActivityKit conformance.
sed -n '/^nonisolated struct TalkActivity/,$p' iOS/Shared/TalkIntent.swift | sed 's/TalkActivity: ActivityAttributes/TalkActivity/' > "$work/App/Content.swift"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"Jarvis",platforms:[.macOS(.v26)],dependencies:[.package(url:"https://github.com/n0-computer/iroh-ffi.git",exact:"2.0.0")],targets:[
.target(name:"Jarvis",dependencies:[.product(name:"IrohLib",package:"iroh-ffi")],path:"App",exclude:["InfoPlist.xcstrings","AppShortcuts.xcstrings"],swiftSettings:[.defaultIsolation(MainActor.self)]),
.testTarget(name:"JarvisTests",dependencies:["Jarvis",.product(name:"IrohLib",package:"iroh-ffi")],path:"Tests",swiftSettings:[.defaultIsolation(MainActor.self)])])
SWIFT
unset AURAFALL_MAC AURAFALL_CODE AURAFALL_SPEECH
swift test --package-path "$work" -j 2
AURAFALL_E2E=1 AURAFALL_IOS_HOST=1 swift test -j 2 --no-parallel --filter e2eIOSApp
