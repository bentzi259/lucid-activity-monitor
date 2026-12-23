import Foundation
import LucidShared

/// A `PrivilegedSource` that can also say how the helper is doing (the sampler puts it into
/// `Snapshot.system.helper`). Additive to the contract.
public protocol HelperHealthReporting: Sendable {
    func helperHealth() async -> HelperHealth
}

/// A `PrivilegedSource` that can start its next fetch early, so the sampler's own work overlaps the wait.
public protocol PrivilegedPrefetching: Sendable {
    /// Starts a fetch when one is due. Returns at once.
    func prefetch()
}

/// A `PrivilegedSource` that can fetch a snapshot newer than "now" (bounded wait). The sampler uses it only
/// when a process is missing from the snapshot it already has (a process born in the last second).
public protocol PrivilegedFresh: Sendable {
    func fresh() async -> HelperSnapshot?
}
