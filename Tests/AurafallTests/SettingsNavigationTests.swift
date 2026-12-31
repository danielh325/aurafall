import AppKit
import Testing
@testable import Aurafall

@MainActor @Test func settingsSidebarHasLocalizedDestinations() {
    for page in SettingsPane.allCases {
        let item = page.item
        #expect(NSImage(systemSymbolName: item.icon, accessibilityDescription: nil) != nil, "\(item.icon)")
        let translated = Interface.translate(item.title, .zh)
        #expect(translated != item.title, "\(item.title)")
        #expect(page.matches(translated, language: .zh))
    }
}

@Test func settingsSearchFindsCommonControls() {
    for (query, expected) in [("face id", SettingsPane.phone), ("FACEID", .phone), ("wake name", .speech),
                              ("quiet hours", .notifications), ("  timing  log ", .usage), ("routines", .memory),
                              ("default colors", .appearance), ("cursor", .general), ("API key", .general), ("voice unlock", .voice), ("屏幕录制", .permissions)] {
        #expect(SettingsPane.allCases.filter { $0.matches(query, language: .en) } == [expected], "\(query)")
    }
}

@MainActor @Test func settingsWindowAdoptsCompactToolbarAndAllowsResizing() async {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 674),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.toolbarStyle = .expanded
    window.contentView = SettingsWindowStyle.WindowView()
    await withCheckedContinuation { done in
        DispatchQueue.main.async { done.resume() }
    }
    #expect(window.styleMask.contains(.resizable))
    #expect(window.toolbarStyle == .unifiedCompact)
}

@Test func settingsQuietPreviewMatchesSchedule() {
    for hours in [QuietHours(from: 1385, to: 497), .init(from: 355, to: 1100),
                  .init(from: 0, to: 0), .init(from: 23, to: 6), .init(from: 0, to: 1439)] {
        let drawn = stride(from: 0, to: 1440, by: 30).flatMap { start in
            hours.portions(in: start..<(start + 30)).flatMap { Array($0) }
        }
        #expect(drawn == QuietHours.range.filter { hours.contains($0) })
    }
}
