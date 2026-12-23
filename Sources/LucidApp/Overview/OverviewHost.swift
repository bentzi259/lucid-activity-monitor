import AppKit
import SwiftUI
import LucidCore
import LucidInsight
import LucidPanels

/// Hosts the SwiftUI Overview in the content pane and decides when anything may move.
@MainActor
final class OverviewHostController: NSViewController {
    weak var delegate: PanelsDelegate?
    let model = OverviewModel()
    private var hosting: NSHostingView<OverviewPage>!
    private var active = false
    private var occluded = false
    private var latest: Snapshot?
    private let observers = ObserverBag()
    /// Tokens held by this host (tests: appearing again must not add any).
    var observerCount: Int { observers.count }

    override func loadView() {
        model.onSelect = { [weak self] id in self?.delegate?.panels(select: id) }
        model.cloud.onSelect = { [weak self] id in if let id { self?.delegate?.panels(select: id) } else { self?.model.setSelected(nil) } }
        hosting = NSHostingView(rootView: OverviewPage(model: model))
        hosting.sizingOptions = []
        view = hosting
        observers.set("picture", name: OverviewPicture.didChange) { [weak self] _ in MainActor.assumeIsolated { self?.pictureChanged() } }
        observers.set("motion", name: MotionSetting.didChange) { [weak self] _ in MainActor.assumeIsolated { self?.applyMotion() } }
        applyMotion()
        FrameCounter.startIfRequested()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard let w = view.window else { return }
        observers.set("occlusion", name: NSWindow.didChangeOcclusionStateNotification, object: w) { [weak self] _ in
            MainActor.assumeIsolated { self?.occlusionChanged() }
        }
        occlusionChanged()
    }

    private func pictureChanged() {
        model.setPicture(OverviewPicture.current)
        applyMotion()
    }

    func setActive(_ on: Bool) { active = on; applyMotion() }

    private func occlusionChanged() {
        occluded = !(view.window?.occlusionState.contains(.visible) ?? true)
        applyMotion()
    }

    /// Nothing moves while the page is not shown or the window is hidden, minimised or covered.
    private func applyMotion() {
        let m = MotionSetting.effective
        let live = active && !occluded
        model.cloud.motion = live ? m.cloud : .still
        model.applyCosmos(motion: m.cosmos, live: live && model.picture == .neuralCosmos)
        model.applyInstruments(motion: m.cosmos, live: live && model.picture == .glassInstruments)
        model.applyVitals(motion: m.cosmos, live: live && model.picture == .holographicVitals)
        model.animates = live && m != .still
        // The Fans and GPU pages read the same flags: they follow the window and the motion setting, not whether the Overview is the open page.
        OVFlags.animates = !occluded && m != .still
        OVFlags.spins = !occluded && m == .full   // endless animations (the fan glyph) are Full only; Calm and Still never loop
        model.richMotion = live && m == .full
    }

    /// The app's selection (from the table, the inspector or a click here): the cloud highlights it.
    func setSelectedID(_ id: String?) { model.setSelected(id) }

    func ingest(_ s: Snapshot) { latest = s; model.ingest(s) }

    /// Publishes for another page that reads this model (the GPU page), whatever the Overview's own visibility.
    func publishForPage(snapshot: Snapshot, findings: [Finding]) { _ = view; model.publish(snapshot, findings: findings) }

    private var staticPublishes = 0
    func update(snapshot: Snapshot, findings: [Finding]) {
        _ = view
        guard active, !occluded else { return }
        // Measurement hook: LUCID_OV_STATIC=1 publishes 3 samples, then freezes the page (cost of the idle page alone).
        if OVDiag.frozen { staticPublishes += 1; if staticPublishes > 3 { return } }
        model.publish(snapshot, findings: findings)
    }
}

/// Diagnostic hook (env LUCID_FRAMES=1): prints "frames t=<s> n=<count>" to stderr every 0.5 s, where n = main run-loop
/// passes that went idle in that window (each animated frame is one pass). Calm must show ~0 between samples.
@MainActor
enum FrameCounter {
    private static var started = false
    nonisolated(unsafe) private static var count = 0
    static func startIfRequested() {
        guard !started, ProcessInfo.processInfo.environment["LUCID_FRAMES"] != nil else { return }
        started = true
        let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { _, _ in count += 1 }
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        let t0 = Date()
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            let n = count; count = 0
            FileHandle.standardError.write(Data(String(format: "frames t=%.1f n=%d\n", Date().timeIntervalSince(t0), max(0, n - 1)).utf8))
        }
        RunLoop.main.add(t, forMode: .common)
    }
}
