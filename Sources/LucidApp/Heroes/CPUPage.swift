import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// The CPU page (sidebar > Resources > CPU): the chip hero on top, the table of every process by CPU below (the same table the page always had).
@MainActor
final class CPUPageController: NSViewController {
    let model: OverviewModel
    let table: ProcessTableController
    init(model: OverviewModel, table: ProcessTableController) { self.model = model; self.table = table; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        let h = NSHostingView(rootView: CPUPage(model: model, table: table))
        h.sizingOptions = []
        view = h
    }
}

struct CPUPage: View {
    let model: OverviewModel
    let table: ProcessTableController
    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    CPUHeroCard(model: model, wide: geo.size.width >= CPUHeroCard.wideMin, sceneHeight: CPUHeroCard.sceneHeight(width: geo.size.width, pageHeight: geo.size.height))
                    HeroTableCard(title: "\u{25C6} ALL PROCESSES \u{00B7} BY CPU", table: table)
                }
                .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 26)
                .frame(width: geo.size.width)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background { PageBackdrop() }
    }
}

/// The page's own process table inside a glass card (fixed height of 8 rows, scrolls inside).
struct HeroTableCard: View {
    static let height: CGFloat = ListTokens.columnHeaderHeight + 8 * 40 + 8
    let title: String
    let table: ProcessTableController
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 10.5, weight: .medium, design: .monospaced)).tracking(1.3).foregroundStyle(.ink(0.55)).padding(.horizontal, 18).padding(.top, 15)
            // Fixed height (8 rows, the table scrolls inside): a height that follows the row count made the page jump every 2 s.
            HeroTableEmbed(table: table).frame(height: HeroTableCard.height)
            .padding(.horizontal, 6).padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .lucidGlassCard(24, flat: OVDiag.flatShots)
    }
}

private struct HeroTableEmbed: NSViewRepresentable {
    let table: ProcessTableController
    func makeNSView(context: Context) -> NSView {
        let c = NSView()
        table.root.embedded = true
        table.root.frame = c.bounds
        table.root.autoresizingMask = [.width, .height]
        c.addSubview(table.root)
        return c
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
