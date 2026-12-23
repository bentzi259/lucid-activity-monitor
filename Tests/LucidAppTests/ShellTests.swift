import AppKit
import SwiftUI
import Testing
import LucidCore
@testable import Lucid

/// Navigation history, launch page and the Overview picture picker. Everything offscreen.
@MainActor
struct ShellTests {
    static let out = NSTemporaryDirectory() + "lucid-test-shell-\(ProcessInfo.processInfo.processIdentifier)"

    // MARK: history model

    private func st(_ k: ViewKind, _ id: String? = nil) -> NavState { NavState(kind: k, selectedID: id) }

    @Test func historyPushBackForward() {
        var h = NavHistory()
        let none1 = h.back(), none2 = h.forward()
        #expect(!h.canGoBack && !h.canGoForward && none1 == nil && none2 == nil)
        h.push(st(.overview)); h.push(st(.apps)); h.push(st(.cpu))
        #expect(h.canGoBack && !h.canGoForward)
        let b1 = h.back(), b2 = h.back()
        #expect(b1 == st(.apps) && b2 == st(.overview))
        #expect(!h.canGoBack && h.canGoForward)
        let f1 = h.forward(), f2 = h.forward(), f3 = h.forward()
        #expect(f1 == st(.apps) && f2 == st(.cpu) && f3 == nil)
    }

    @Test func historyIgnoresDuplicatesAndClearsForward() {
        var h = NavHistory()
        let first = h.push(st(.overview)), again = h.push(st(.overview))
        #expect(first && !again)                 // the same place twice is one entry
        h.push(st(.apps, "a")); h.push(st(.apps, "b"))
        #expect(h.entries.count == 3)
        _ = h.back()
        #expect(h.canGoForward)
        h.push(st(.memory))                              // a new navigation drops "b"
        #expect(!h.canGoForward)
        #expect(h.entries == [st(.overview), st(.apps, "a"), st(.memory)])
        h.replaceCurrent(st(.memory, "x"))
        #expect(h.entries.count == 3 && h.current == st(.memory, "x"))
    }

    // MARK: shell

    @Test func launchShowsOverviewAndBackRestoresPageAndRow() {
        let shell = ShellController(expandAll: false, series: nil)
        #expect(shell.currentKind == .overview)
        #expect(!shell.canGoBack)
        shell.apply(AppearanceRenderTests.snapshot())
        shell.sidebar(didSelect: .apps)
        shell.sidebar(didSelect: .cpu)
        shell.sidebar(didSelect: .cpu)                   // same page again: nothing new
        #expect(shell.history.entries.count == 3)
        let id = AppearanceRenderTests.snapshot().groups[0].id
        shell.panels(select: id)                         // a jump on the CPU page to a row
        #expect(shell.currentKind == .cpu && shell.history.entries.count == 4)
        for _ in 0..<3 { shell.apply(AppearanceRenderTests.snapshot()) }   // refresh ticks record nothing
        #expect(shell.history.entries.count == 4)
        shell.goBack(nil)                                // the CPU page as it was, before the jump
        #expect(shell.currentKind == .cpu && shell.history.current?.selectedID == nil)
        shell.goBack(nil)
        #expect(shell.currentKind == .apps)
        shell.goBack(nil)
        #expect(shell.currentKind == .overview)
        #expect(!shell.canGoBack && shell.canGoForward)
        shell.goForward(nil)
        #expect(shell.currentKind == .apps)
        shell.window.close()
    }

    @Test func toolbarHasBackForwardAndGoMenuKeys() throws {
        let shell = ShellController(expandAll: false, series: nil)
        let tb = try #require(shell.window.toolbar)
        let ids = shell.toolbarDefaultItemIdentifiers(tb).map(\.rawValue)
        #expect(ids.firstIndex(of: "lucid.navigate") == (ids.firstIndex(of: "NSToolbarToggleSidebarItem") ?? -2) + 1)
        let item = shell.toolbar(tb, itemForItemIdentifier: .init("lucid.navigate"), willBeInsertedIntoToolbar: true) as? NSToolbarItemGroup
        #expect(item?.subitems.count == 2 && item?.subitems[0].isEnabled == false)
        let back = NSMenuItem(title: "Back", action: #selector(ShellController.goBack(_:)), keyEquivalent: "[")
        #expect(!shell.validateMenuItem(back))
        shell.sidebar(didSelect: .memory)
        #expect(shell.validateMenuItem(back))
    }

    // MARK: picture picker

    @Test func pickerChangesTheSharedSetting() {
        let saved = UserDefaults.standard.string(forKey: OverviewPicture.key)
        defer { UserDefaults.standard.set(saved, forKey: OverviewPicture.key) }
        for p in OverviewPicture.allCases {
            PictureSwitcher.choose(p)
            #expect(UserDefaults.standard.string(forKey: "overviewPicture") == p.rawValue)
            #expect(OverviewPicture.current == p)        // what View > Overview Picture reads
        }
    }

    @Test func toolbarRenders() async throws {
        try? FileManager.default.createDirectory(atPath: Self.out, withIntermediateDirectories: true)
        for dark in [false, true] {
            let shell = ShellController(expandAll: false, series: nil)
            shell.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            shell.apply(AppearanceRenderTests.snapshot())
            shell.sidebar(didSelect: .apps)
            for _ in 0..<4 { shell.window.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(150)) }
            if let png = shell.snapshotPNG(), let rep = NSBitmapImageRep(data: png) {
                try png.write(to: URL(fileURLWithPath: "\(Self.out)/window-\(dark ? "dark" : "light").png"))
                _ = rep
            }
            shell.window.close()
        }
    }

    @Test func pictureRenders() async throws {
        OVDiag.flatShots = true
        defer { OVDiag.flatShots = false }
        try? FileManager.default.createDirectory(atPath: Self.out, withIntermediateDirectories: true)
        for p in OverviewPicture.allCases {
            for dark in [false, true] {
                let model = OverviewModel()
                model.picture = p
                let snap = AppearanceRenderTests.snapshot()
                model.animates = false
                model.ingest(snap); model.publish(snap, findings: [])
                let host = NSHostingView(rootView: OverviewPage(model: model))
                host.sizingOptions = []
                let rep = await AppearanceRenderTests.render(host, size: AppearanceRenderTests.sizes.overview, dark: dark)
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(Self.out)/picture-\(p.rawValue)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
