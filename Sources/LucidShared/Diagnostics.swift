import Foundation

/// The one switch behind every debug and test hook (the `LUCID_*` environment variables and the probe
/// command-line options). Off in a normal release build: the app removes every `LUCID_*` variable from its
/// own environment at launch, and the probe options refuse to run.
///
/// Turn it on with `LUCID_DIAGNOSTICS=1` in the environment, or for good with
/// `defaults write io.github.bentzi259.lucid diagnostics -bool YES`. Debug builds always have it on.
/// `--dump-capabilities`, `--helper-status` and `--unregister-helper` are not hooks and always work.
public enum Diagnostics {
    public static let envName = "LUCID_DIAGNOSTICS"
    public static let defaultsKey = "diagnostics"

    /// Pure rule, for tests.
    public static func isEnabled(env: [String: String], defaultsFlag: Bool, debugBuild: Bool) -> Bool {
        debugBuild || defaultsFlag || env[envName] == "1"
    }

    public static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Decided once per process.
    public static let enabled: Bool = isEnabled(
        env: ProcessInfo.processInfo.environment,
        defaultsFlag: UserDefaults.standard.bool(forKey: defaultsKey),
        debugBuild: isDebugBuild)

    /// Removes every `LUCID_*` variable except the switch itself from this process, so no hook deeper in the
    /// code can see one. Call first thing in `main`, before any code reads the environment.
    @discardableResult
    public static func scrubEnvironment() -> [String] {
        var removed: [String] = []
        for key in ProcessInfo.processInfo.environment.keys where key.hasPrefix("LUCID_") && key != envName {
            unsetenv(key)
            removed.append(key)
        }
        return removed.sorted()
    }

    /// Command-line options that are always available (safe, and used by users and the uninstall script).
    public static let publicOptions: Set<String> = ["--dump-capabilities", "--helper-status", "--unregister-helper"]
    /// Options that need the diagnostics switch.
    public static let diagnosticOptions: Set<String> = ["--register-helper", "--open-login-items", "--engine-check",
                                                         "--helper-ping", "--helper-sample", "--helper-compare", "--dead-sim"]

    /// Diagnostic options present in `arguments` that are not allowed to run (empty when diagnostics are on).
    public static func refusedOptions(in arguments: [String], enabled: Bool) -> [String] {
        enabled ? [] : arguments.filter { diagnosticOptions.contains($0) }
    }
}
