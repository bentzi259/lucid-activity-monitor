import AppKit
import SwiftUI
import LucidCore
import LucidDesign
import LucidInsight

/// What a hero view gives the Wow layer: a camera, a hit test, a way to light one object. The hero views already own the real logic (their own
/// `slot(at:)`, `setHovered`); the conformances in WowScenes.swift only forward to it.
@MainActor
final class WowSceneState {
    var hero: WowHero?
    /// The selected object stays lit while the pointer is away (the popover has it).
    var pinned: Int?
    var cam = WowCam()
}

@MainActor
protocol WowSceneView: NSView {
    var wow: WowSceneState { get }
    func wowHit(at p: NSPoint) -> WowHit?
    /// Lights one object (the same dim-the-rest the pointer hover gives); nil clears it.
    func wowLight(_ slot: Int?)
    /// Where the object is on screen, as fractions of the view (x right, y down); nil when the hero cannot tell.
    func wowFocus(_ slot: Int) -> CGPoint?
    /// Draw frames for a moment (the camera is moving).
    func wowWake(_ seconds: Double)
}

/// A hero card's own data for the Wow layer. Registered by the card when it appears; the closures read the card's live model.
struct WowBinding {
    var describe: (WowHit) -> WowCard?
    /// The object that belongs to a table row (GPU window, network flow, app tower); nil when the row has no object.
    var slotForRow: (String) -> Int? = { _ in nil }
    /// Sets the card's own hover (the legend pill lights with the object).
    var hover: (Int?) -> Void = { _ in }
}

@MainActor
final class WowCenter: NSObject, NSPopoverDelegate {
    static let shared = WowCenter()

    var snapshot: Snapshot?
    var bindings: [WowHero: WowBinding] = [:]
    /// The shell selects the row (table, inspector). Set once by the ShellController.
    var onSelectRow: ((String) -> Void)?
    private struct Weak { weak var v: (any WowSceneView)? }
    private var views: [Weak] = []
    private var popover: NSPopover?
    private(set) var selected: (hero: WowHero, slot: Int)?
    private weak var selectedView: (any WowSceneView)?
    private var lit: [ObjectIdentifier: Bool] = [:]
    private var monitors: [Any] = []
    private var replacing = false

    // MARK: registration

    func attach(_ v: any WowSceneView, hero: WowHero) {
        v.wow.hero = hero
        views.removeAll { $0.v == nil || $0.v === v }
        views.append(Weak(v: v))
        installMonitors()
    }
    func visibleViews(for hero: WowHero? = nil) -> [any WowSceneView] {
        views.compactMap(\.v).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && (hero == nil || $0.wow.hero == hero) }
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let down = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            MainActor.assumeIsolated { self?.mouseDown(e) }
            return e
        }
        let key = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard e.keyCode == 53, let s = self, s.selected != nil || s.tourActive else { return false }
                // Esc belongs to a sheet, another window or a text field being edited; only a press in a window showing a hero ends the selection.
                guard let w = e.window, w.sheetParent == nil, w.attachedSheet == nil, !(w.firstResponder is NSTextView),
                      (s.tourActive || s.visibleViews().contains(where: { $0.window === w })) else { return false }
                s.escape(); return true
            }
            return handled ? nil : e
        }
        monitors = [down, key].compactMap { $0 }
    }

    // MARK: click -> camera, row, popover

    private func mouseDown(_ e: NSEvent) {
        guard let w = e.window else { return }
        for v in visibleViews() where v.window === w {
            let p = v.convert(e.locationInWindow, from: nil)
            guard v.bounds.contains(p), let hero = v.wow.hero, let hit = v.wowHit(at: p) else { continue }
            select(view: v, hero: hero, hit: hit, at: p)
            return
        }
    }

    func select(view v: any WowSceneView, hero: WowHero, hit: WowHit, at p: NSPoint?) {
        guard let b = bindings[hero], var card = b.describe(hit) else { return }
        if card.rowID == nil { card.rowID = hit.rowID }
        replacing = popover?.isShown == true
        popover?.close()
        replacing = false
        if let old = selectedView, old !== v { old.wow.cam.reset(animated: !WowMotion.reduce); old.wowWake(WowMotion.cameraDuration + 0.2) }
        selected = (hero, hit.slot); selectedView = v; v.wow.pinned = hit.slot
        // camera: towards the object (the pointer's own point when the hero cannot say where the object is)
        let f = p.map { CGPoint(x: $0.x / max(1, v.bounds.width), y: $0.y / max(1, v.bounds.height)) } ?? v.wowFocus(hit.slot) ?? CGPoint(x: 0.5, y: 0.5)
        v.wow.cam.go(zoom: WowCam.clickZoom, fx: f.x, fy: f.y, animated: !WowMotion.reduce)
        b.hover(hit.slot); v.wowLight(hit.slot); v.wowWake(WowMotion.cameraDuration + 0.25)
        if let id = card.rowID { onSelectRow?(id) }
        let at = p ?? CGPoint(x: v.bounds.width * f.x, y: v.bounds.height * f.y)
        // after the click event: a transient popover shown inside it would see the same mouse-down and close at once
        DispatchQueue.main.async { [weak self, weak v] in if let v, self?.selected?.slot == hit.slot { self?.present(card, from: v, at: at) } }
    }

    private func present(_ card: WowCard, from v: NSView, at p: CGPoint) {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !WowMotion.reduce
        pop.delegate = self
        let host = NSHostingController(rootView: WowCardView(card: card))
        pop.contentViewController = host
        host.view.setFrameSize(host.sizeThatFits(in: NSSize(width: 320, height: 600)))
        pop.contentSize = host.view.frame.size
        let edge: NSRectEdge = p.x < v.bounds.midX ? .maxX : .minX
        pop.show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1), of: v, preferredEdge: edge)
        popover = pop
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated { if !replacing { reset() } }
    }

    /// Esc, click-away or a new page: the camera flies back and the object is let go.
    func reset() {
        selectedView?.wow.pinned = nil
        if let v = selectedView, let s = selected {
            v.wow.cam.reset(animated: !WowMotion.reduce)
            v.wowLight(nil); bindings[s.hero]?.hover(nil)
            v.wowWake(WowMotion.cameraDuration + 0.2)
        }
        selected = nil; selectedView = nil
    }
    /// The page changed: the popover and the selection go.
    func pageChanged() { popover?.close(); reset() }
    func escape() {
        if tourActive { endTour() }
        popover?.close()
        reset()
    }

    // MARK: table row hover -> object

    func rowHover(_ id: String?) {
        for v in visibleViews() {
            guard let hero = v.wow.hero, let b = bindings[hero] else { continue }
            let key = ObjectIdentifier(v)
            if let id, let slot = b.slotForRow(id) {
                lit[key] = true; b.hover(slot); v.wowLight(slot)
            } else if lit[key] == true, selected == nil {
                lit[key] = false; b.hover(nil); v.wowLight(nil)
            }
        }
    }

    // MARK: tour (WowTourRunner.swift)
    var tourActive: Bool { tour != nil }
    var tour: WowTourRunner?
    func endTour() { tour?.finish(); tour = nil }
}

/// The popover's content.
struct WowCardView: View {
    let card: WowCard
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.ink(0.95)).lineLimit(2)
                Spacer(minLength: 8)
                if let v = card.value { Text(v).font(.system(size: 12.5, weight: .medium, design: .monospaced)).foregroundStyle(.ink(0.85)).monospacedDigit() }
            }
            Text(card.body).font(.system(size: 12.5)).foregroundStyle(.ink(0.78)).fixedSize(horizontal: false, vertical: true)
            if let h = card.hint {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lightbulb").font(.system(size: 11)).foregroundStyle(.ink(0.55)).padding(.top, 1)
                    Text(h).font(.system(size: 12)).foregroundStyle(.ink(0.62)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if card.rowID != nil { Text("Selected in the list").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.ink(0.4)) }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }
}
