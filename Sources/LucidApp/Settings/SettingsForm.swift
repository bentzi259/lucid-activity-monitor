import AppKit

/// The look every Settings tab shares: a labels column (right-aligned) and a controls column, with a short
/// secondary-colour note under a control only where one is needed.
@MainActor
enum SettingsForm {
    static let width: CGFloat = 540
    static let inset: CGFloat = 24
    static let labelWidth: CGFloat = 160
    static let gap: CGFloat = 12
    static var controlWidth: CGFloat { width - 2 * inset - labelWidth - gap }

    static func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        l.font = .systemFont(ofSize: 13)
        return l
    }

    static func note(_ text: String) -> NSTextField {
        let n = NSTextField(wrappingLabelWithString: text)
        n.font = .systemFont(ofSize: 11)
        n.textColor = .secondaryLabelColor
        n.preferredMaxLayoutWidth = controlWidth
        n.isSelectable = false
        return n
    }

    /// One form row: an optional label, a control and an optional note under the control.
    struct Row {
        var label: String?
        var control: NSView
        var note: NSView?
        init(_ label: String? = nil, _ control: NSView, note: NSView? = nil) { self.label = label; self.control = control; self.note = note }
    }

    enum Item { case row(Row), separator }

    static func build(_ items: [Item]) -> NSView {
        let grid = NSGridView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.columnSpacing = gap
        grid.rowSpacing = 6
        var gap: CGFloat = 0
        for item in items {
            switch item {
            case .separator:
                gap = 14   // the next row starts a new group: more space above it
            case .row(let row):
                let l: NSView = row.label.map { label($0) } ?? NSView()
                let r = grid.addRow(with: [l, row.control])
                r.topPadding = gap; gap = 0
                r.rowAlignment = .firstBaseline
                if let n = row.note {
                    let nr = grid.addRow(with: [NSView(), n])
                    nr.topPadding = -2
                    nr.yPlacement = .top
                }
            }
        }
        grid.column(at: 0).width = labelWidth
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = controlWidth
        grid.column(at: 1).xPlacement = .leading
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(grid)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: width),
            grid.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: inset),
            grid.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -inset),
            grid.topAnchor.constraint(equalTo: holder.topAnchor, constant: 22),
            grid.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -22),
        ])
        return holder
    }
}

/// A tab: builds its form once and tells the tab view how big it wants to be.
@MainActor
class SettingsTabController: NSViewController {
    var items: [SettingsForm.Item] { [] }
    func refresh() {}

    override func loadView() {
        let v = SettingsForm.build(items)
        view = v
        v.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: SettingsForm.width, height: v.fittingSize.height)
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        view.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: SettingsForm.width, height: view.fittingSize.height)
    }
}
