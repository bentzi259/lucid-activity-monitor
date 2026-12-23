import Foundation

/// Mach absolute-time ticks to nanoseconds. Apple silicon ticks at 24 MHz (timebase 125/3), so the
/// helper and the app must scale by the same rule to share one clock.
public enum MachTime {
    /// `t * numer / denom` without overflowing for any realistic uptime: split into whole and remainder.
    @inline(__always)
    public static func toNs(_ t: UInt64, numer: UInt64, denom: UInt64) -> UInt64 {
        guard denom != 0 else { return t }
        if numer == denom { return t }
        return (t / denom) &* numer &+ ((t % denom) &* numer) / denom
    }

    public static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(tb.denom))
    }()

    @inline(__always)
    public static func toNs(_ t: UInt64) -> UInt64 { toNs(t, numer: timebase.numer, denom: timebase.denom) }
}
