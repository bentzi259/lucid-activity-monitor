import AppKit
import Testing
import LucidCore
import LucidDesign
@testable import LucidInsight
@testable import Lucid

/// Identity in the pages: the Overview's second line and the Project / Task grouping of the tables.
@MainActor
struct IdentityUITests {
    /// pids 216...220 are the "Code" app in AppearanceRenderTests.snapshot(); 221...225 Slack.
    static func ids() -> IdentityView {
        func id(_ kind: IdentityKind, _ title: String, key: String? = nil, repo: String? = nil) -> ProcessIdentity {
            ProcessIdentity(kind: kind, title: title, source: "test", project: repo, groupKey: key, repo: repo, startSec: 1)
        }
        return IdentityView(identities: [217: id(.claude, "Release planning", key: "s1", repo: "web"),
                        218: id(.vscode, "file watcher"), 219: id(.vscode, "file watcher"),
                        222: id(.tool, "vite", repo: "web")])
    }

    @Test func usingMostRowsGetTheNamedParts() {
        let model = OverviewModel()
        model.identityView = { Self.ids() }
        let snap = AppearanceRenderTests.snapshot()
        model.ingest(snap); model.publish(snap, findings: [])
        let mem = model.live.rank[.memory]!.value
        let code = mem.first { $0.id == "code" }
        #expect(code?.detail.contains("file watcher") == true)
        #expect(code?.detail.contains("Release planning") == true)
        #expect(code?.full.contains("file watcher (2)") == true)
        #expect(mem.first { $0.id == "safari" }?.detail == "")                     // nothing named: empty line, the row keeps its height
        // the structure the page lays out does not carry the text: it never re-lays out for a new line
        let rows = model.rowsMemory
        model.identityView = { IdentityView() }
        var s2 = snap; s2.timestampNs = 2
        model.ingest(s2); model.publish(s2, findings: [])
        #expect(model.rowsMemory == rows)
        #expect(model.live.rank[.memory]!.value.first { $0.id == "code" }?.detail == "")
    }

    @Test func tableGroupsByTaskAndProjectAndBack() async throws {
        let c = ProcessTableController(kind: .memory, expandAll: true)
        c.identityView = { Self.ids() }
        let size = CGSize(width: 1100, height: 800)
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        c.root.frame = CGRect(origin: .zero, size: size)
        win.contentView = c.root
        let snap = AppearanceRenderTests.snapshot()
        c.apply(snap)
        func topRows() -> [Node] { (0..<c.outline.numberOfRows).compactMap { c.outline.item(atRow: $0) as? Node }.filter { c.outline.level(forItem: $0) == 0 } }
        #expect(topRows().count == snap.groups.count)

        c.setGrouping(.task)
        let task = topRows()
        let session = try #require(task.first { $0.name == "Release planning" })
        #expect(session.isGroup && session.subtitle.hasPrefix("Claude Code session"))
        #expect(session.procCount == 1)
        #expect(task.first { $0.name == "Code" }?.procCount == 4)                 // one process left for the session
        #expect(task.contains { $0.name.contains("vite") })

        // selecting the synthetic row tells the inspector about its main process
        var told: [String?] = []
        c.onSelect = { told.append($0) }
        #expect(c.select(id: session.id))
        #expect(told.last == "217-1")

        c.setGrouping(.project)
        let proj = topRows()
        let web = try #require(proj.first { $0.name == "web" })
        #expect(web.procCount == 2 && web.subtitle.hasPrefix("Project"))

        c.setGrouping(.app)
        #expect(topRows().count == snap.groups.count)
        #expect(UserDefaults.standard.string(forKey: "grouping.memory") == "app")
        win.contentView = nil
    }

    @Test func processesPageIsFlatUntilGrouped() {
        let c = ProcessTableController(kind: .processes, expandAll: false)
        c.identityView = { Self.ids() }
        let snap = AppearanceRenderTests.snapshot()
        c.apply(snap)
        #expect(c.outline.numberOfRows == snap.processCount)
        c.setGrouping(.task)
        #expect(c.outline.numberOfRows < snap.processCount)                      // groups, collapsed
        c.setGrouping(.app)
        #expect(c.outline.numberOfRows == snap.processCount)
    }
}
