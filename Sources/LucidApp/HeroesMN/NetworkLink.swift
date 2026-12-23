import Foundation
import CoreWLAN
import SystemConfiguration
import Darwin

/// What is known about the active network link, read without Location permission: the default route's interface (SystemConfiguration),
/// and for Wi-Fi the CoreWLAN fields that are readable unprivileged (PHY mode, band, channel, width, RSSI, noise, transmit rate; the SSID is not).
struct NetworkLink: Equatable {
    enum Kind: Equatable { case wifi, wired, none }
    var kind: Kind = .none
    var iface = ""
    var name = ""                  // "Ethernet", "Thunderbolt Bridge", "USB 10/100/1000 LAN" (the system's own name for the port)
    var wifiPresent = false        // a Wi-Fi interface exists (so "Wi-Fi: not in use" is a true thing to say)
    var wiredPresent = false
    var phy: Int? = nil, band: Int? = nil, channel: Int? = nil, width: Int? = nil
    var rssi: Int? = nil, noise: Int? = nil, txMbps: Double? = nil
    var linkMbps: Double? = nil    // wired: the interface's reported link speed
}

enum NetworkText {
    /// CWPHYMode: 1 a, 2 b, 3 g, 4 n, 5 ac, 6 ax, 7 be. The Wi-Fi generation name when there is one.
    static func phyName(_ phy: Int?, band: Int?) -> String? {
        switch phy {
        case 1: return "Wi-Fi (802.11a)"
        case 2: return "Wi-Fi (802.11b)"
        case 3: return "Wi-Fi (802.11g)"
        case 4: return "Wi-Fi 4 (802.11n)"
        case 5: return "Wi-Fi 5 (802.11ac)"
        case 6: return band == 3 ? "Wi-Fi 6E (802.11ax)" : "Wi-Fi 6 (802.11ax)"
        case 7: return "Wi-Fi 7 (802.11be)"
        default: return nil
        }
    }
    /// CWChannelBand: 1 = 2.4 GHz, 2 = 5 GHz, 3 = 6 GHz.
    static func bandName(_ b: Int?) -> String? { b == 1 ? "2.4 GHz" : b == 2 ? "5 GHz" : b == 3 ? "6 GHz" : nil }
    /// CWChannelWidth: 1 = 20, 2 = 40, 3 = 80, 4 = 160 MHz.
    static func widthName(_ w: Int?) -> String? { w.flatMap { [1: "20 MHz", 2: "40 MHz", 3: "80 MHz", 4: "160 MHz"][$0] } }
    static func linkSpeed(_ mbps: Double) -> String { mbps >= 1000 ? String(format: mbps.truncatingRemainder(dividingBy: 1000) == 0 ? "%.0f Gbps" : "%.1f Gbps", mbps / 1000) : String(format: "%.0f Mbps", mbps) }
    /// The Wi-Fi description line: only the parts that were read.
    static func wifiLine(_ l: NetworkLink) -> String {
        var p: [String] = []
        if let n = phyName(l.phy, band: l.band) { p.append(n) } else { p.append("Wi-Fi") }
        if let b = bandName(l.band) { p.append(b) }
        if let c = l.channel { p.append("channel \(c)") }
        if let w = widthName(l.width) { p.append(w) }
        return p.joined(separator: " \u{00B7} ")
    }
    static func dbm(_ v: Int) -> String { "\u{2212}\(abs(v)) dBm" }
    /// Signal quality 0...1 from RSSI: -90 dBm is nothing, -45 dBm is as good as it gets.
    static func quality(rssi: Int?) -> Double { rssi.map { max(0, min(1, (Double($0) + 90) / 45)) } ?? 0 }
    static func signalWord(rssi: Int) -> String { rssi >= -55 ? "excellent" : rssi >= -65 ? "good" : rssi >= -75 ? "fair" : "weak" }
}

@MainActor
enum NetworkLinkReader {
    private static let store = SCDynamicStoreCreate(nil, "Lucid" as CFString, nil, nil)
    private static var names: [String: String] = [:]

    static func primaryInterface() -> String? {
        guard let s = store, let g = SCDynamicStoreCopyValue(s, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return nil }
        return g["PrimaryInterface"] as? String
    }
    /// bsd name to the system's own name for the port ("Thunderbolt Bridge", ...), cached.
    static func portName(_ bsd: String) -> String {
        if let n = names[bsd] { return n }
        for i in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            if let b = SCNetworkInterfaceGetBSDName(i) as String?, let n = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? { names[b] = n }
        }
        return names[bsd] ?? "Ethernet"
    }
    /// The reported link speed (bits per second to Mbps) of an interface.
    static func baudMbps(_ bsd: String) -> Double? {
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0 else { return nil }
        defer { freeifaddrs(ifa) }
        var p = ifa
        while let q = p {
            if String(cString: q.pointee.ifa_name) == bsd, q.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let d = q.pointee.ifa_data {
                let b = d.assumingMemoryBound(to: if_data.self).pointee.ifi_baudrate
                if b > 0 { return Double(b) / 1e6 }
            }
            p = q.pointee.ifa_next
        }
        return nil
    }

    static func read() -> NetworkLink {
        var l = NetworkLink()
        let wifi = CWWiFiClient.shared().interface()
        let wname = wifi?.interfaceName
        l.wifiPresent = wifi != nil
        let primary = primaryInterface()
        let associated = wifi.map { $0.powerOn() && $0.rssiValue() != 0 } ?? false
        func fillWifi(_ w: CWInterface) {
            l.kind = .wifi; l.iface = w.interfaceName ?? ""
            let r = w.rssiValue(), n = w.noiseMeasurement(), tx = w.transmitRate()
            l.rssi = r != 0 ? r : nil; l.noise = n != 0 ? n : nil; l.txMbps = tx > 0 ? tx : nil
            let pm = Int(w.activePHYMode().rawValue); l.phy = pm > 0 ? pm : nil
            if let ch = w.wlanChannel() { l.channel = ch.channelNumber; let b = Int(ch.channelBand.rawValue), cw = Int(ch.channelWidth.rawValue); l.band = b > 0 ? b : nil; l.width = cw > 0 ? cw : nil }
        }
        if let p = primary, p == wname, let w = wifi, associated { fillWifi(w); return l }
        if let p = primary, p.hasPrefix("en"), p != wname {
            l.kind = .wired; l.iface = p; l.name = portName(p); l.linkMbps = baudMbps(p); l.wiredPresent = true; return l
        }
        // a tunnel (VPN) is the route: the physical link under it is what is drawn
        if let w = wifi, associated, primary != nil { fillWifi(w); return l }
        return l
    }
}
