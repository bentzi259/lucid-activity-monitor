import AppKit

/// Test hook helper: a real screen capture of one of THIS app's own windows, glass and blur included.
/// CGWindowListCreateImage is marked unavailable in the macOS 26 SDK headers but still works at run time, and
/// capturing the app's own windows needs no Screen Recording permission. cacheDisplay (the old LUCID_SNAPSHOT
/// path) drops Liquid Glass, blur and backdrop layers, so it cannot judge the real look.
public enum WindowCapture {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// PNG of the window as it is on screen now, or nil if the call is missing or the window is not on screen.
    @MainActor
    public static func png(of window: NSWindow) -> Data? {
        guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(sym, to: CreateImage.self)
        // kCGWindowListOptionIncludingWindow = 1 << 3; kCGWindowImageBoundsIgnoreFraming = 1 << 0
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), ProcessInfo.processInfo.environment["LUCID_CAP_OPAQUE"] != nil ? (1 << 0) | (1 << 1) : 1 << 0)?.takeRetainedValue() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
