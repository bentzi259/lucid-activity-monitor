import AppKit
import QuartzCore
import LucidCore
import LucidDesign

/// The living process cloud. Core Animation only: every moving thing is a layer animated in the
/// render server, so the app does nothing between samples. Full runs one slow rotation as keyframe animations
/// (no timers, no per-frame work); Calm glides for 0.6 s after each update and rests; Still jumps.
@MainActor
open class ProcessCloudView: NSView {
    public var onSelect: ((String?) -> Void)?
    /// What VoiceOver reads for the whole cloud ("Process cloud, 122 processes, largest: ...").
    public var accessibilitySummary = "Process cloud"
    open override func isAccessibilityElement() -> Bool { true }
    open override func accessibilityRole() -> NSAccessibility.Role? { .image }
    open override func accessibilityLabel() -> String? { accessibilitySummary }
    public var motion: CloudMotion = .calm { didSet { if motion != oldValue { motionChanged() } } }
    /// Draws the deep graphite-to-indigo backdrop with soft nebula glows and stars. Turn off to sit on another background.
    public var drawsBackdrop: Bool = true { didSet { backdrop.isHidden = !drawsBackdrop } }

    // MARK: layers
    private let stage = CALayer()
    private let backdrop = CALayer()
    private let linkLayer = CAShapeLayer()
    private let hubLinkLayer = CAShapeLayer()
    private let focusLinkLayer = CAShapeLayer()
    private let reticle = CAShapeLayer()
    private let tooltip = CloudTooltip(frame: .zero)

    private final class NodeLayers {
        let box = CALayer()      // follows the track (position, depth, perspective scale)
        let glow = CALayer()
        let core = CALayer()
        var breathing = false
        var colorKey = ""
        init() {
            glow.anchorPoint = CGPoint(x: 0.5, y: 0.5); core.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            glow.opacity = 0; core.opacity = 0
            box.addSublayer(glow); box.addSublayer(core)
        }
    }
    private final class ClusterLayers {
        let box = CALayer()
        let nebula = CALayer()
        let label = CATextLayer()
        let labelBox = CALayer()
        init() { box.addSublayer(nebula); nebula.opacity = 0 }
    }
    private var nodeLayers: [String: NodeLayers] = [:]
    private var clusterLayers: [String: ClusterLayers] = [:]
    private var labelLayers: [String: CATextLayer] = [:]
    private var pulseLayers: [CALayer] = []
    private var pulseKey = ""

    // MARK: model
    private var nodes: [String: CloudNode] = [:]
    private var order: [CloudNode] = []
    private var plan = CloudLayout()
    private var lastPos: [String: CGPoint] = [:]
    private var selected: String?
    private var hovered: String?
    private var geometryKey = ""
    private var updates = 0
    private var active = true
    private var tracking: NSTrackingArea?
    /// The cloud's own look follows the view's appearance (updated only when the appearance changes).
    private var light = false

    // Full-mode rotation clock
    private var restAngle = 0.55
    private var fullBase = 0.0
    private var fullT0 = 0.0
    private var fullRunning = false
    private let turnSeconds = 90.0
    private let frames = 48

    public override init(frame: NSRect) { super.init(frame: frame); setup() }
    public required init?(coder: NSCoder) { super.init(coder: coder); setup() }

    private func setup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        layer?.addSublayer(backdrop)
        layer?.addSublayer(stage)
        backdrop.zPosition = -10000
        for l in [linkLayer, hubLinkLayer, focusLinkLayer] {
            l.fillColor = nil; l.lineCap = .round; l.zPosition = -900
            stage.addSublayer(l)
        }
        linkLayer.lineWidth = 0.7; hubLinkLayer.lineWidth = 0.5; focusLinkLayer.lineWidth = 1.3
        styleStatic()
        focusLinkLayer.zPosition = -800
        reticle.fillColor = nil
        reticle.lineWidth = 1.2
        reticle.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        reticle.zPosition = 9000
        reticle.opacity = 0
        let p = CGMutablePath()
        let c = CGPoint(x: 22, y: 22)
        p.addArc(center: c, radius: 13, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        for a in stride(from: 0.0, to: Double.pi * 2, by: Double.pi / 2) {
            p.move(to: CGPoint(x: c.x + 17 * cos(a), y: c.y + 17 * sin(a)))
            p.addLine(to: CGPoint(x: c.x + 22 * cos(a), y: c.y + 22 * sin(a)))
        }
        reticle.path = p
        stage.addSublayer(reticle)
        addSubview(tooltip)
        backdrop.isHidden = false
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    /// Link, focus and reticle colours for the current look.
    private func styleStatic() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if light {
            linkLayer.strokeColor = CGColor(srgbRed: 0.33, green: 0.30, blue: 0.78, alpha: 0.30)
            hubLinkLayer.strokeColor = CGColor(srgbRed: 0.33, green: 0.30, blue: 0.78, alpha: 0.10)
            focusLinkLayer.strokeColor = CGColor(srgbRed: 0.04, green: 0.50, blue: 0.69, alpha: 0.9)
        } else {
            linkLayer.strokeColor = CGColor(srgbRed: 0.55, green: 0.5, blue: 1, alpha: 0.26)
            hubLinkLayer.strokeColor = CGColor(srgbRed: 0.5, green: 0.5, blue: 1, alpha: 0.09)
            focusLinkLayer.strokeColor = CGColor(srgbRed: 0.31, green: 0.84, blue: 1, alpha: 0.9)
        }
        reticle.strokeColor = CloudSprites.cyan(light).cgColor
        CATransaction.commit()
    }

    /// System or user changed light/dark: swap sprites, backdrop and colours once. No work between appearance changes.
    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let nowLight = !Palette.isDark(effectiveAppearance)
        guard nowLight != light else { return }
        light = nowLight
        styleStatic()
        backdropSize = .zero
        renderBackdrop()
        tooltip.setLight(light)
        withTransaction(false) {
            for nl in nodeLayers.values { nl.colorKey = ""; nl.core.contents = CloudSprites.core(light: light) }
            for cl in clusterLayers.values { cl.nebula.contents = nil }
            for l in pulseLayers { l.removeFromSuperlayer() }
            pulseLayers.removeAll()
        }
        if !nodeLayers.isEmpty { motionChanged() }   // rebuilds geometry, labels, pulses and visuals
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: public API

    public func update(nodes inNodes: [CloudNode], animated: Bool) {
        var list = inNodes
        if list.count > 200 {
            list.sort { ($0.footprintBytes ?? 0) > ($1.footprintBytes ?? 0) }
            list = Array(list.prefix(200))
            if let s = selected, let n = inNodes.first(where: { $0.id == s }), !list.contains(where: { $0.id == s }) { list.append(n) }
        }
        order = list
        nodes = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        plan = CloudMath.layout(list)
        updates += 1
        let anim = animated && motion != .still && active && window != nil
        withTransaction(anim) {
            syncLayers()
            rebuildGeometry(force: false)
            applyVisuals()
            updateFocus()
        }
        if let h = hovered { if let n = nodes[h] { tooltip.set(n) } else { setHovered(nil) } }
    }

    public func setSelected(_ id: String?) {
        let v = (id != nil && nodes[id!] != nil) ? id : nil
        if v == selected && (v != nil) == (reticle.opacity > 0) { return }
        selected = v
        let anim = motion != .still && active
        withTransaction(anim) { applyVisuals(); updateFocus() }
    }

    public func pulse(id: String, kind: CloudEvent) {
        guard motion != .still, active, window != nil, bounds.width > 10 else { return }
        let pt: CGPoint
        if let l = nodeLayers[id] { pt = l.box.presentation()?.position ?? l.box.position }
        else if let p = lastPos[id] { pt = p } else { return }
        let col: NSColor = kind == .start ? CloudSprites.green(light) : (kind == .exit ? CloudSprites.red(light) : CloudSprites.amber(light))
        let ring = CAShapeLayer()
        let r: CGFloat = 16
        ring.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
        ring.fillColor = col.withAlphaComponent(0.10).cgColor
        ring.strokeColor = col.cgColor
        ring.lineWidth = 1.3
        ring.position = pt
        ring.opacity = 0
        ring.zPosition = 8000
        stage.addSublayer(ring)
        let dur = 1.15
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.25; s.toValue = kind == .exit ? 2.8 : 3.4
        let o = CAKeyframeAnimation(keyPath: "opacity"); o.values = [0.0, 0.95, 0.0]; o.keyTimes = [0, 0.12, 1]
        let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = dur
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(g, forKey: "ripple")
        CATransaction.commit()
        // A second, softer ring a beat later.
        let ring2 = CAShapeLayer()
        ring2.path = ring.path; ring2.fillColor = nil; ring2.strokeColor = col.withAlphaComponent(0.6).cgColor
        ring2.lineWidth = 1; ring2.position = pt; ring2.opacity = 0; ring2.zPosition = 8000
        stage.addSublayer(ring2)
        let g2 = g.copy() as! CAAnimationGroup; g2.beginTime = CACurrentMediaTime() + 0.18; g2.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring2.removeFromSuperlayer() }
        ring2.add(g2, forKey: "ripple")
        CATransaction.commit()
    }

    // MARK: lifecycle / visibility

    open override var isFlipped: Bool { false }
    open override var acceptsFirstResponder: Bool { false }
    open override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = false
        layer?.contentsScale = window?.backingScaleFactor ?? 2
        visibilityChanged()
        rebuildGeometry(force: true)
    }
    open override func viewDidHide() { super.viewDidHide(); visibilityChanged() }
    open override func viewDidUnhide() { super.viewDidUnhide(); visibilityChanged() }
    open override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        for l in nodeLayers.values { l.glow.contentsScale = s; l.core.contentsScale = s }
        for l in labelLayers.values { l.contentsScale = s }
    }
    open override func layout() {
        super.layout()
        stage.frame = bounds
        backdrop.frame = bounds
        renderBackdrop()
        withTransaction(false) { rebuildGeometry(force: false); applyVisuals(); updateFocus() }
    }

    @objc private func visibilityChanged() {
        let vis = window != nil && (window?.occlusionState.contains(.visible) ?? false) && !isHiddenOrHasHiddenAncestor
        guard vis != active else { return }
        active = vis
        let now = CACurrentMediaTime()
        if !vis {
            let t = stage.convertTime(now, from: nil)
            stage.speed = 0; stage.timeOffset = t
        } else {
            let t = stage.timeOffset
            stage.speed = 1; stage.timeOffset = 0; stage.beginTime = 0
            stage.beginTime = stage.convertTime(now, from: nil) - t
        }
    }

    private func motionChanged() {
        withTransaction(false) {
            leaveFullIfNeeded()
            rebuildGeometry(force: true)
            applyVisuals()
            updateFocus()
        }
    }

    // MARK: transactions

    private func withTransaction(_ animated: Bool, _ body: () -> Void) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.4)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1.0))
        } else { CATransaction.setDisableActions(true) }
        body()
        CATransaction.commit()
    }

    // MARK: layer set

    private func syncLayers() {
        let scale = window?.backingScaleFactor ?? 2
        // nodes
        for n in order where nodeLayers[n.id] == nil {
            let nl = NodeLayers()
            nl.glow.contentsScale = scale; nl.core.contentsScale = scale
            nl.core.contents = CloudSprites.core(light: light)
            stage.addSublayer(nl.box)
            nodeLayers[n.id] = nl
        }
        for (id, nl) in nodeLayers where nodes[id] == nil {
            lastPos[id] = nl.box.presentation()?.position ?? nl.box.position
            nodeLayers[id] = nil
            if CATransaction.disableActions() { nl.box.removeFromSuperlayer() }
            else {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.45)
                CATransaction.setCompletionBlock { nl.box.removeFromSuperlayer() }
                nl.glow.opacity = 0; nl.core.opacity = 0
                CATransaction.commit()
            }
        }
        if lastPos.count > 400 { lastPos = lastPos.filter { nodeLayers[$0.key] != nil } }
        // clusters
        for c in plan.clusters where clusterLayers[c.id] == nil && c.members.count >= 2 {
            let cl = ClusterLayers()
            cl.nebula.contentsScale = scale
            cl.box.zPosition = -1000
            stage.addSublayer(cl.box)
            clusterLayers[c.id] = cl
        }
        let live = Set(plan.clusters.filter { $0.members.count >= 2 }.map(\.id))
        for (id, cl) in clusterLayers where !live.contains(id) {
            clusterLayers[id] = nil
            if CATransaction.disableActions() { cl.box.removeFromSuperlayer() }
            else {
                CATransaction.begin(); CATransaction.setAnimationDuration(0.45)
                CATransaction.setCompletionBlock { cl.box.removeFromSuperlayer() }
                cl.nebula.opacity = 0
                CATransaction.commit()
            }
        }
    }

    // MARK: geometry (positions, links, labels) driven by tracks

    private struct Track { var pts: [CGPoint]; var z: [CGFloat]; var sc: [CGFloat]; var depth: [Float]; var z2: [Double] }

    private var rx: CGFloat { bounds.width * 0.38 }
    private var ry: CGFloat { bounds.height * 0.34 }
    private var uiScale: CGFloat { max(0.7, min(1.6, min(bounds.width, bounds.height) / 380)) }

    private func track(_ p: V3, angles: [Double]) -> Track {
        var t = Track(pts: [], z: [], sc: [], depth: [], z2: [])
        let ox = bounds.midX, oy = bounds.midY - 6
        for a in angles {
            let q = CloudMath.project(p, angle: a)
            t.pts.append(CGPoint(x: ox + q.x * rx * 1.25, y: oy + q.y * ry * 1.25))
            t.z.append(CGFloat(-q.z * 40))
            t.sc.append(CGFloat(q.sc))
            t.depth.append(Float(max(0.28, min(1, 0.66 - q.z * 0.42))))
            t.z2.append(q.z)
        }
        return t
    }

    private func leaveFullIfNeeded() {
        guard fullRunning else { return }
        let local = stage.convertTime(CACurrentMediaTime(), from: nil)
        let ph = ((local - fullT0) / turnSeconds).truncatingRemainder(dividingBy: 1)
        restAngle = fullBase + ph * 2 * .pi
        fullRunning = false
        geometryKey = ""
        for l in nodeLayers.values { l.glow.removeAnimation(forKey: "breath"); l.breathing = false }
        for l in pulseLayers { l.removeFromSuperlayer() }
        pulseLayers = []; pulseKey = ""
        for key in ["t-pos", "t-z", "t-sc", "t-op", "t-path"] {
            for l in nodeLayers.values { l.box.removeAnimation(forKey: key) }
            for l in clusterLayers.values { l.box.removeAnimation(forKey: key); l.labelBox.removeAnimation(forKey: key) }
            for l in [linkLayer, hubLinkLayer, focusLinkLayer] { l.removeAnimation(forKey: key) }
            reticle.removeAnimation(forKey: key)
            for l in labelLayers.values { l.removeAnimation(forKey: key) }
        }
    }

    private func rebuildGeometry(force: Bool) {
        guard bounds.width > 20, bounds.height > 20 else { return }
        let wantFull = motion == .full && active && window != nil
        if wantFull && !fullRunning {
            fullBase = restAngle
            fullT0 = stage.convertTime(CACurrentMediaTime(), from: nil)
            fullRunning = true
            geometryKey = ""
        } else if !wantFull && fullRunning {
            leaveFullIfNeeded()
        }
        let key = "\(Int(bounds.width))x\(Int(bounds.height))|\(wantFull)|\(restAngle)|" + order.map { "\($0.id)\($0.groupID)\($0.parentID ?? "")" }.joined(separator: ",")
        if key == geometryKey && !force { return }
        geometryKey = key

        let full = fullRunning
        let angles: [Double] = full ? (0...frames).map { fullBase + Double($0) / Double(frames) * 2 * .pi } : [restAngle]
        var tracks: [String: Track] = [:]
        for (id, p) in plan.pos where nodes[id] != nil { tracks[id] = track(p, angles: angles) }

        for (id, nl) in nodeLayers {
            guard let t = tracks[id] else { continue }
            applyTrack(nl.box, t, full: full, withOpacity: true)
        }
        // clusters: nebula follows the cluster centre
        var clusterTracks: [String: Track] = [:]
        for c in plan.clusters { clusterTracks[c.id] = track(c.center, angles: angles) }
        for c in plan.clusters {
            guard let cl = clusterLayers[c.id], let t = clusterTracks[c.id] else { continue }
            applyTrack(cl.box, t, full: full, withOpacity: false)
        }
        for (id, t) in tracks { lastPos[id] = t.pts[0] }

        // links
        var normal: [(String, String)] = [], hub: [(String, String)] = []
        for n in order { if let p = n.parentID, tracks[p] != nil, tracks[n.id] != nil { if p == plan.hubID { hub.append((p, n.id)) } else { normal.append((p, n.id)) } } }
        func path(_ pairs: [(String, String)], _ k: Int) -> CGPath {
            let m = CGMutablePath()
            for (a, b) in pairs { m.move(to: tracks[a]!.pts[k]); m.addLine(to: tracks[b]!.pts[k]) }
            return m
        }
        setPath(linkLayer, pairs: normal, full: full, path: path)
        setPath(hubLinkLayer, pairs: hub, full: full, path: path)
        focusPairs = normal + hub
        focusTracks = tracks

        placeLabels(tracks: clusterTracks, nodeTracks: tracks, full: full)
        if full { buildPulses(tracks: tracks, normal: normal, hub: hub) }
        reticleTrack = (selected.flatMap { tracks[$0] }, full)
        positionReticle()
    }

    private var focusPairs: [(String, String)] = []
    private var focusTracks: [String: Track] = [:]
    private var reticleTrack: (Track?, Bool) = (nil, false)

    private func setPath(_ layer: CAShapeLayer, pairs: [(String, String)], full: Bool, path: ([(String, String)], Int) -> CGPath) {
        layer.removeAnimation(forKey: "t-path")
        if full {
            layer.path = path(pairs, 0)
            let a = CAKeyframeAnimation(keyPath: "path")
            a.values = (0...frames).map { path(pairs, $0) }
            a.duration = turnSeconds; a.repeatCount = .infinity; a.beginTime = fullT0; a.isRemovedOnCompletion = false
            layer.add(a, forKey: "t-path")
        } else {
            let p = path(pairs, 0)
            let oid = ObjectIdentifier(layer)
            let same = linkCounts[oid] == pairs.count
            linkCounts[oid] = pairs.count
            layer.path = p
            if !same && layer.path != nil && !CATransaction.disableActions() {
                layer.opacity = 0
                CATransaction.begin(); CATransaction.setDisableActions(false); CATransaction.setAnimationDuration(0.6); layer.opacity = 1; CATransaction.commit()
            }
        }
    }

    private var linkCounts: [ObjectIdentifier: Int] = [:]

    private func applyTrack(_ layer: CALayer, _ t: Track, full: Bool, withOpacity: Bool) {
        for k in ["t-pos", "t-z", "t-sc", "t-op"] { layer.removeAnimation(forKey: k) }
        if full {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.position = t.pts[0]; layer.zPosition = withOpacity ? t.z[0] : -1000; layer.transform = CATransform3DMakeScale(t.sc[0], t.sc[0], 1)
            if withOpacity { layer.opacity = t.depth[0] }
            CATransaction.commit()
            func kf(_ path: String, _ values: [Any]) {
                let a = CAKeyframeAnimation(keyPath: path)
                a.values = values; a.duration = turnSeconds; a.repeatCount = .infinity; a.beginTime = fullT0
                a.isRemovedOnCompletion = false
                layer.add(a, forKey: path == "position" ? "t-pos" : path == "zPosition" ? "t-z" : path == "opacity" ? "t-op" : "t-sc")
            }
            kf("position", t.pts.map { NSValue(point: $0) })
            if withOpacity { kf("zPosition", t.z.map { NSNumber(value: Double($0)) }); kf("opacity", t.depth.map { NSNumber(value: $0) }) }
            kf("transform.scale", t.sc.map { NSNumber(value: Double($0)) })
        } else {
            // Only what really moved is touched: an unchanged property starts no animation, so a quiet sample commits
            // almost nothing and the render server has nothing to glide.
            if abs(layer.position.x - t.pts[0].x) > 0.75 || abs(layer.position.y - t.pts[0].y) > 0.75 { layer.position = t.pts[0] }
            let zp = withOpacity ? t.z[0] : -1000
            if abs(layer.zPosition - zp) > 2 { layer.zPosition = zp }
            if abs(layer.transform.m11 - t.sc[0]) > 0.01 || layer.transform.m22 != layer.transform.m11 { layer.transform = CATransform3DMakeScale(t.sc[0], t.sc[0], 1) }
            if withOpacity, abs(layer.opacity - t.depth[0]) > 0.03 { layer.opacity = t.depth[0] }
        }
    }

    // MARK: labels

    private func placeLabels(tracks: [String: Track], nodeTracks: [String: Track], full: Bool) {
        let top = plan.clusters.filter { $0.members.count >= 2 || ($0.footprint > 0) }.sorted { $0.footprint > $1.footprint }.prefix(6)
        let live = Set(top.map(\.id))
        for (id, l) in labelLayers where !live.contains(id) { l.removeFromSuperlayer(); labelLayers[id] = nil }
        let scale = window?.backingScaleFactor ?? 2
        struct Item { var c: CloudCluster; var size: CGSize; var layer: CATextLayer }
        var items: [Item] = []
        for c in top {
            let l: CATextLayer
            if let e = labelLayers[c.id] { l = e } else {
                l = CATextLayer(); l.alignmentMode = .center; l.contentsScale = scale; l.zPosition = 7000; l.truncationMode = .end
                stage.addSublayer(l); labelLayers[c.id] = l
            }
            let s = NSMutableAttributedString(string: c.name, attributes: [.font: NSFont.systemFont(ofSize: 10.5 * min(uiScale, 1.2), weight: .semibold), .foregroundColor: light ? NSColor(srgbRed: 0.08, green: 0.09, blue: 0.29, alpha: 0.92) : NSColor(white: 1, alpha: 0.9)])
            s.append(NSAttributedString(string: "  \(c.members.count)", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 9 * min(uiScale, 1.2), weight: .regular), .foregroundColor: light ? NSColor(srgbRed: 0.30, green: 0.28, blue: 0.62, alpha: 0.85) : NSColor(srgbRed: 0.7, green: 0.72, blue: 1, alpha: 0.55)]))
            l.string = s
            let sz = s.size()
            let w = min(ceil(sz.width) + 6, bounds.width * 0.4)
            l.bounds = CGRect(x: 0, y: 0, width: w, height: ceil(sz.height) + 2)
            items.append(Item(c: c, size: CGSize(width: w, height: ceil(sz.height) + 2), layer: l))
        }
        let n = tracks.values.first?.pts.count ?? 1
        var pos: [[CGPoint]] = Array(repeating: [], count: items.count)
        var opa: [[Float]] = Array(repeating: [], count: items.count)
        for k in 0..<n {
            var placed: [CGRect] = []
            for (i, it) in items.enumerated() {
                guard let t = tracks[it.c.id] else { pos[i].append(.zero); opa[i].append(0); continue }
                let own = Set(it.c.members)
                var top = t.pts[k].y, bottom = t.pts[k].y
                for m in it.c.members { if let mt = nodeTracks[m] { top = max(top, mt.pts[k].y); bottom = min(bottom, mt.pts[k].y) } }
                let up = top - t.pts[k].y + 12 * uiScale, down = t.pts[k].y - bottom + 12 * uiScale
                var chosen: CGRect?
                for dy in [up, -down, up + 16, -down - 16, up + 32, -down - 32] {
                    var cx = t.pts[k].x
                    cx = min(max(cx, it.size.width / 2 + 8), bounds.width - it.size.width / 2 - 8)
                    let r = CGRect(x: cx - it.size.width / 2, y: t.pts[k].y + dy - (dy > 0 ? 0 : it.size.height), width: it.size.width, height: it.size.height)
                    if r.minY < 8 || r.maxY > bounds.height - 8 { continue }
                    if placed.contains(where: { $0.insetBy(dx: -6, dy: -3).intersects(r) }) { continue }
                    let box = r.insetBy(dx: -9, dy: -7)
                    if nodeTracks.contains(where: { !own.contains($0.key) && box.contains($0.value.pts[k]) }) { continue }
                    chosen = r; break
                }
                if let r = chosen {
                    placed.append(r)
                    pos[i].append(CGPoint(x: r.midX, y: r.midY))
                    opa[i].append(Float(max(0.35, min(1, 0.95 - t.z2[k] * 0.55))))
                } else {
                    pos[i].append(pos[i].last ?? t.pts[k]); opa[i].append(0)
                }
            }
        }
        for (i, it) in items.enumerated() {
            let l = it.layer
            l.removeAnimation(forKey: "t-pos"); l.removeAnimation(forKey: "t-op")
            if full {
                CATransaction.begin(); CATransaction.setDisableActions(true); l.position = pos[i][0]; l.opacity = opa[i][0]; CATransaction.commit()
                let a = CAKeyframeAnimation(keyPath: "position"); a.values = pos[i].map { NSValue(point: $0) }
                let b = CAKeyframeAnimation(keyPath: "opacity"); b.values = opa[i].map { NSNumber(value: $0) }
                for x in [a, b] { x.duration = turnSeconds; x.repeatCount = .infinity; x.beginTime = fullT0; x.isRemovedOnCompletion = false }
                l.add(a, forKey: "t-pos"); l.add(b, forKey: "t-op")
            } else { l.position = pos[i][0]; l.opacity = opa[i][0] }
        }
    }

    // MARK: pulses along links (Full only; baked into the 90 s loop so the render server runs them)

    private func buildPulses(tracks: [String: Track], normal: [(String, String)], hub: [(String, String)]) {
        var cand: [(String, String, Double)] = []
        for (a, b) in normal + hub { if let c = nodes[b]?.cpuCores, c >= 0.03 { cand.append((a, b, c)) } }
        cand.sort { $0.2 > $1.2 }
        let pick = Array(cand.prefix(24))
        let key = pick.map { "\($0.0)>\($0.1)" }.sorted().joined(separator: ",")
        if key == pulseKey && !pulseLayers.isEmpty { return }
        pulseKey = key
        for l in pulseLayers { l.removeFromSuperlayer() }
        pulseLayers = []
        let scale = window?.backingScaleFactor ?? 2
        for (a, b, cpu) in pick {
            guard let ta = tracks[a], let tb = tracks[b] else { continue }
            let cycles = Int(20 + 40 * min(1, cpu / 1.5))                // 20...60 passes per 90 s turn = 4.5 s ... 1.5 s each
            let per = 10
            let n = cycles * per
            let ph = Double(CloudMath.hash(a + b) % 1000) / 1000
            var pts: [NSValue] = [], ops: [NSNumber] = []
            for i in 0...n {
                let u = (Double(i) / Double(per) + ph).truncatingRemainder(dividingBy: 1)
                let f = Double(i) / Double(n) * Double(frames)
                let k0 = min(frames - 1, Int(f)), fr = CGFloat(f - Double(k0))
                func p(_ t: Track) -> CGPoint { CGPoint(x: t.pts[k0].x + (t.pts[k0 + 1].x - t.pts[k0].x) * fr, y: t.pts[k0].y + (t.pts[k0 + 1].y - t.pts[k0].y) * fr) }
                let A = p(ta), B = p(tb)
                pts.append(NSValue(point: CGPoint(x: A.x + (B.x - A.x) * CGFloat(u), y: A.y + (B.y - A.y) * CGFloat(u))))
                ops.append(NSNumber(value: sin(u * .pi) * (0.5 + 0.4 * min(1, cpu))))
            }
            let l = CALayer()
            let d = CGFloat(10 + 8 * min(1, cpu)) * uiScale
            l.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            l.contents = cpu > 0.8 ? CloudSprites.dotAmber(light: light) : CloudSprites.dotCyan(light: light)
            l.contentsScale = scale; l.zPosition = 600
            l.position = pts[0].pointValue; l.opacity = 0
            let pa = CAKeyframeAnimation(keyPath: "position"); pa.values = pts
            let oa = CAKeyframeAnimation(keyPath: "opacity"); oa.values = ops
            for x in [pa, oa] { x.duration = turnSeconds; x.repeatCount = .infinity; x.beginTime = fullT0; x.isRemovedOnCompletion = false }
            l.add(pa, forKey: "t-pos"); l.add(oa, forKey: "t-op")
            stage.addSublayer(l)
            pulseLayers.append(l)
        }
    }

    // MARK: visuals (sizes, colours, brightness) : implicit 0.6 s glide in Calm/Full

    private func nodeMetrics(_ n: CloudNode) -> (core: CGFloat, glow: CGFloat, glowAlpha: Float, coreAlpha: Float, amber: Bool) {
        let s = uiScale
        let mb = Double(n.footprintBytes ?? 0) / 1_048_576
        var r = (n.footprintBytes == nil ? 1.5 : 2.3 + 0.11 * mb.squareRoot()) * s
        r = min(r, 12 * s)
        let cpu = n.cpuCores ?? 0
        var lift: CGFloat = 1
        if n.id == selected { lift = 1.4 } else if n.id == hovered { lift = 1.2 }
        let glow = (r * 2 * 3.0 + CGFloat(min(cpu, 4)) * 26 * s + 12 * s) * lift
        let ga: Float = n.cpuCores == nil ? 0.3 : Float(0.38 + 0.6 * min(1, cpu * 1.2))
        let ca: Float = n.cpuCores == nil ? 0.4 : Float(0.55 + 0.45 * min(1, cpu * 2))
        return (r * 2.1 * lift, glow, ga, ca, cpu > 0.8)
    }

    private func applyVisuals() {
        let breathing = fullRunning
        for n in order {
            guard let nl = nodeLayers[n.id] else { continue }
            let m = nodeMetrics(n)
            let idx = Int(CloudMath.hash(n.groupID) % UInt64(CloudMath.paletteCount))
            let ck = m.amber ? "a" : "\(idx)"
            if ck != nl.colorKey { nl.colorKey = ck; nl.glow.contents = m.amber ? CloudSprites.glowAmber(light: light) : CloudSprites.glow(idx, light: light) }
            if abs(nl.glow.bounds.width - m.glow) > max(2, m.glow * 0.04) { nl.glow.bounds = CGRect(x: 0, y: 0, width: m.glow, height: m.glow) }
            if abs(nl.core.bounds.width - m.core) > max(0.5, m.core * 0.04) { nl.core.bounds = CGRect(x: 0, y: 0, width: m.core, height: m.core) }
            if abs(nl.glow.opacity - m.glowAlpha) > 0.04 { nl.glow.opacity = m.glowAlpha }
            if abs(nl.core.opacity - m.coreAlpha) > 0.04 { nl.core.opacity = m.coreAlpha }
            if breathing != nl.breathing {
                nl.breathing = breathing
                if breathing {
                    let a = CABasicAnimation(keyPath: "transform.scale")
                    a.fromValue = 0.93; a.toValue = 1.1; a.autoreverses = true; a.repeatCount = .infinity
                    let h = Double(CloudMath.hash(n.id) % 1000) / 1000
                    a.duration = 2.6 + 2.4 * h; a.timeOffset = h * 3
                    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    nl.glow.add(a, forKey: "breath")
                } else { nl.glow.removeAnimation(forKey: "breath") }
            }
        }
        let rxp = rx * 1.25, ryp = ry * 1.25
        for c in plan.clusters {
            guard let cl = clusterLayers[c.id] else { continue }
            if cl.nebula.contents == nil { cl.nebula.contents = CloudSprites.nebula(c.colorIndex, light: light); cl.nebula.contentsScale = window?.backingScaleFactor ?? 2 }
            let w = max(40, CGFloat(c.radius) * 2 * rxp * 1.35), h = max(40, CGFloat(c.radius) * 2 * ryp * 1.35)
            if abs(cl.nebula.bounds.width - w) > 3 || abs(cl.nebula.bounds.height - h) > 3 { cl.nebula.bounds = CGRect(x: 0, y: 0, width: w, height: h) }
            let no = Float(min(0.85, 0.45 + 0.05 * Double(c.members.count)))
            if abs(cl.nebula.opacity - no) > 0.02 { cl.nebula.opacity = no }
        }
    }

    // MARK: focus (hover/selection): link highlight, reticle

    private func updateFocus() {
        let focus = hovered ?? selected
        let key = "t-path"
        focusLinkLayer.removeAnimation(forKey: key)
        guard let f = focus, !focusTracks.isEmpty else { focusLinkLayer.path = nil; positionReticle(); return }
        let pairs = focusPairs.filter { $0.0 == f || $0.1 == f }
        func path(_ k: Int) -> CGPath {
            let m = CGMutablePath()
            for (a, b) in pairs { if let ta = focusTracks[a], let tb = focusTracks[b] { m.move(to: ta.pts[min(k, ta.pts.count - 1)]); m.addLine(to: tb.pts[min(k, tb.pts.count - 1)]) } }
            return m
        }
        focusLinkLayer.path = path(0)
        if fullRunning {
            let a = CAKeyframeAnimation(keyPath: "path"); a.values = (0...frames).map { path($0) }
            a.duration = turnSeconds; a.repeatCount = .infinity; a.beginTime = fullT0; a.isRemovedOnCompletion = false
            focusLinkLayer.add(a, forKey: key)
        }
        positionReticle()
    }

    private func positionReticle() {
        reticle.removeAnimation(forKey: "t-pos")
        let wasHidden = reticle.opacity == 0
        guard let sel = selected, let t = focusTracks[sel] else { reticle.opacity = 0; return }
        reticle.opacity = 0.95
        if fullRunning && t.pts.count > 1 {
            CATransaction.begin(); CATransaction.setDisableActions(true); reticle.position = t.pts[0]; CATransaction.commit()
            let a = CAKeyframeAnimation(keyPath: "position"); a.values = t.pts.map { NSValue(point: $0) }
            a.duration = turnSeconds; a.repeatCount = .infinity; a.beginTime = fullT0; a.isRemovedOnCompletion = false
            reticle.add(a, forKey: "t-pos")
        } else { reticle.position = t.pts[0] }
        if wasHidden && motion != .still && active {
            let s = CASpringAnimation(keyPath: "transform.scale")
            s.fromValue = 1.9; s.toValue = 1; s.damping = 14; s.stiffness = 220; s.mass = 1; s.duration = s.settlingDuration
            reticle.add(s, forKey: "land")
        }
    }

    // MARK: backdrop (rendered once per size)

    private var backdropSize = CGSize.zero
    private func renderBackdrop() {
        guard drawsBackdrop, bounds.width > 20, bounds.size != backdropSize else { return }
        backdropSize = bounds.size
        let scale = window?.backingScaleFactor ?? 2
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> [CGFloat] { [r, g, b, a].map { CGFloat($0) } }
        let top = light ? c(0.975, 0.97, 1.0) : c(0.035, 0.04, 0.075), bottom = light ? c(0.885, 0.88, 0.985) : c(0.075, 0.055, 0.19)
        let lin = CGGradient(colorSpace: cs, colorComponents: top + bottom, locations: [0, 1], count: 2)!
        ctx.drawLinearGradient(lin, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: 0), options: [])
        func glow(_ x: Double, _ y: Double, _ r: Double, _ rgb: (Double, Double, Double), _ a: Double) {
            let g = CGGradient(colorSpace: cs, colorComponents: c(rgb.0, rgb.1, rgb.2, a) + c(rgb.0, rgb.1, rgb.2, 0), locations: [0, 1], count: 2)!
            let p = CGPoint(x: CGFloat(w) * x, y: CGFloat(h) * y)
            ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: CGFloat(r) * CGFloat(max(w, h)), options: [])
        }
        if light {
            glow(0.30, 0.62, 0.55, (0.45, 0.42, 1.0), 0.20)
            glow(0.82, 0.25, 0.45, (0.30, 0.68, 0.98), 0.16)
            glow(0.55, 0.95, 0.40, (0.95, 0.52, 0.80), 0.12)
        } else {
            glow(0.30, 0.62, 0.55, (0.40, 0.30, 0.95), 0.20)
            glow(0.82, 0.25, 0.45, (0.18, 0.62, 0.95), 0.12)
            glow(0.55, 0.95, 0.40, (0.55, 0.25, 0.85), 0.10)
        }
        var r = CloudMath.Rng(7)
        for _ in 0..<Int(bounds.width * bounds.height / 2600) {
            let x = r.next() * Double(w), y = r.next() * Double(h), s = r.next()
            // Dark: stars. Light: faint indigo dust.
            ctx.setFillColor(light ? CGColor(srgbRed: 0.33, green: 0.30, blue: 0.78, alpha: CGFloat(0.05 + 0.16 * s * s))
                                   : CGColor(srgbRed: 0.75, green: 0.8, blue: 1, alpha: CGFloat(0.12 + 0.35 * s * s)))
            let d = CGFloat(scale) * (s > 0.93 ? 1.6 : 1)
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: d, height: d))
        }
        backdrop.contents = ctx.makeImage()
        backdrop.contentsScale = scale
    }

    // MARK: mouse

    open override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t); tracking = t
    }

    private func hit(_ p: CGPoint) -> String? {
        var best: (String, CGFloat)?
        for (id, nl) in nodeLayers {
            guard let pos = nl.box.presentation()?.position, let n = nodes[id] else { continue }
            let rr = max(7, nodeMetrics(n).core * 0.5 + 5)
            let d = hypot(pos.x - p.x, pos.y - p.y)
            if d <= rr, best == nil || d < best!.1 { best = (id, d) }
        }
        return best?.0
    }

    open override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        setHovered(hit(p), at: p)
    }
    open override func mouseExited(with event: NSEvent) { setHovered(nil) }
    open override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let id = hit(p)
        setSelected(id)
        onSelect?(id)
    }

    private func setHovered(_ id: String?, at p: CGPoint? = nil) {
        if id == hovered {
            if id != nil, let p { placeTooltip(near: p) }
            return
        }
        hovered = id
        withTransaction(motion != .still && active) { applyVisuals(); updateFocus() }
        guard let id, let n = nodes[id] else { tooltip.isHidden = true; return }
        tooltip.set(n); tooltip.isHidden = false
        placeTooltip(near: p ?? nodeLayers[id]?.box.presentation()?.position ?? .zero)
    }

    private func placeTooltip(near p: CGPoint) {
        var x = p.x + 16, y = p.y - tooltip.frame.height - 14
        if x + tooltip.frame.width > bounds.width - 6 { x = p.x - tooltip.frame.width - 16 }
        if y < 6 { y = p.y + 16 }
        x = max(6, x); y = min(max(6, y), bounds.height - tooltip.frame.height - 6)
        tooltip.setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// Test/demo hook: behaves like the pointer resting on that node.
    public func debugHover(id: String?) { setHovered(id) }
}
