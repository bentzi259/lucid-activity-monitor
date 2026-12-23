import Foundation
import IOKit.ps
import QuartzCore

/// One frame-rate policy for every Metal host (the heroes and the Overview pictures).
///   interacting (pointer, focus): the display rate, capped at 60 (30 when the machine is constrained);
///   easing (a sample or a spring is settling): 30;
///   ambient (nothing changed): 30 (flow and drift keep moving; never a 10 fps judder).
/// Calm hosts run a slower steady animation (`calmAmbient` at `calmFPS`); Still hosts draw once.
public enum HeroPacing {
    public static let boostCap: Float = 60
    /// LUCID_FPS=n (measuring only) sets the easing and idle rate.
    static let fpsOverride: Float? = ProcessInfo.processInfo.environment["LUCID_FPS"].flatMap(Float.init)
    public static let easingFPS: Float = fpsOverride ?? 30
    /// Nothing changed but the picture still moves (flow, drift): the same smooth 30. A 10 fps drop made moving content judder and look stuck.
    public static let idleFPS: Float = fpsOverride ?? 30
    /// The Overview picture in Full on power: a steady 60. At 30 its drifting scene looks choppy; 60 costs about 4 points of app CPU more
    /// than 30 with frames on time (p95 16.7 ms).
    public static let overviewFPS: Float = fpsOverride ?? 60
    /// The Overview's rate: at least `overviewFPS` unless power is constrained (battery, Low Power, heat).
    public static func overview(_ f: Float, displayMax: Float, constrained: Bool = PowerPolicy.isConstrained) -> Float {
        constrained ? f : min(displayMax, max(f, overviewFPS))
    }
    /// Calm (battery, Low Power, thermal serious): a slower steady animation (40 % speed at 20 fps), never stop-start between samples.
    public static let calmAmbient = 0.4
    public static let calmFPS: Float = 20
    public static var calmRange: CAFrameRateRange { CAFrameRateRange(minimum: 15, maximum: calmFPS, preferred: calmFPS) }

    public enum Activity: Sendable { case interacting, easing, ambient }

    public static func fps(_ a: Activity, secondsSinceChange: Double, constrained: Bool, displayMax: Float) -> Float {
        switch a {
        case .interacting: return min(displayMax, constrained ? easingFPS : boostCap)
        case .easing: return min(displayMax, easingFPS)
        case .ambient: return min(displayMax, idleFPS)
        }
    }

    /// The range to ask a CADisplayLink for: a tight band around the wanted rate, so the system can idle between frames.
    public static func range(for fps: Float) -> CAFrameRateRange {
        CAFrameRateRange(minimum: max(5, fps * 0.8), maximum: fps, preferred: fps)
    }
}

/// Per host: remembers when the scene last had something to do, so that "ambient" turns into the idle rate 3 s later.
public struct HeroPacer: Sendable {
    public private(set) var lastActive = 0.0
    public init() {}
    /// The rate for this frame. `now` is CACurrentMediaTime().
    public mutating func fps(_ a: HeroPacing.Activity, now: Double, constrained: Bool = PowerPolicy.isConstrained, displayMax: Float = 60) -> Float {
        if a != .ambient || lastActive == 0 { lastActive = now }
        return HeroPacing.fps(a, secondsSinceChange: now - lastActive, constrained: constrained, displayMax: displayMax)
    }
    public mutating func reset() { lastActive = 0 }
}

/// Battery, Low Power Mode or a serious / critical thermal state: heroes and pictures drop from Full to Calm.
public enum PowerPolicy {
    public static func constrained(lowPower: Bool, thermal: ProcessInfo.ThermalState, onBattery: Bool) -> Bool {
        lowPower || onBattery || thermal == .serious || thermal == .critical
    }

    nonisolated(unsafe) private static var cached: (at: TimeInterval, onBattery: Bool) = (0, false)
    private static let lock = NSLock()

    /// True while the Mac runs on its battery (read at most every 5 s).
    public static var onBattery: Bool {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if now - cached.at < 5 && cached.at > 0 { return cached.onBattery }
        var b = false
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let t = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            b = t == kIOPSBatteryPowerValue
        }
        cached = (now, b)
        return b
    }

    public static var isConstrained: Bool {
        let p = ProcessInfo.processInfo
        return constrained(lowPower: p.isLowPowerModeEnabled, thermal: p.thermalState, onBattery: onBattery)
    }

    /// Notification names that mean "re-evaluate".
    public static let changeNotifications: [Notification.Name] = [.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification]
}
