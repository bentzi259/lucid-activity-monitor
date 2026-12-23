import Foundation

/// The smallest USB-C adapter Apple ships with a Mac model, by `hw.model`. Used only to judge a charger:
/// a charger of at least this size is "right", and Apple's own charger is never called weak.
///
/// Values are Apple's published "Power adapter" lines in each model's tech specs. Only models where that
/// number is unambiguous for the identifier are listed. A model that is not listed (a new Mac, or one that
/// ships with different adapters per configuration, such as the 14-inch Pro with 67 W or 96 W) gets a
/// conservative fallback in `ChargeDiagnosis`: nothing is judged beyond "clearly too small".
public enum AppleChargers {
    static let table: [String: Int] = [
        // MacBook Air
        "MacBookAir10,1": 30,                      // M1, 13-inch
        "Mac14,2": 30,                             // M2, 13-inch (35 W dual-port is an option)
        "Mac14,15": 35,                            // M2, 15-inch
        "Mac15,12": 30,                            // M3, 13-inch
        "Mac15,13": 35,                            // M3, 15-inch
        "Mac16,12": 30,                            // M4, 13-inch
        "Mac16,13": 35,                            // M4, 15-inch
        // MacBook Pro, 13-inch
        "MacBookPro17,1": 61,                      // M1
        "Mac14,7": 67,                             // M2
        // MacBook Pro, 14-inch (67 W with the 8-core Pro chip; the 10-core and Max configurations ship 96 W or more)
        "MacBookPro18,3": 67, "Mac14,9": 67,        // M1 Pro, M2 Pro
        // MacBook Pro, 16-inch (always 140 W)
        "MacBookPro18,1": 140, "MacBookPro18,2": 140,   // M1 Pro / Max
        "Mac14,10": 140, "Mac14,6": 140,                // M2 Pro / Max
    ]

    /// Watts Apple ships with this model, nil when unknown.
    public static func suppliedWatts(model: String?) -> Int? { model.flatMap { table[$0] } }
}
