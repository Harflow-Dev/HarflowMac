import Foundation

// MARK: - PreferenceIsolation

/// Decides, once per process, where the app keeps its preferences.
///
/// The shipped identity (`dev.harflow.mac`) uses `UserDefaults.standard`, exactly as before. Every other
/// identity — a Check build, a benchmark or fixture copy, a test host, an XCTest runner, or no bundle
/// identifier at all — keeps its settings in an absolute-path suite under its own `HOME`
/// (`<HOME>/Library/Application Support/<bundle id>/isolated-preferences.plist`). cfprefsd ignores `HOME`
/// for the standard domain, so a non-production launch that used `.standard` would write into the real
/// `~/Library/Preferences`. There is deliberately no environment switch: the decision follows the
/// identity, so it cannot fail open.
///
/// For an isolated identity a missing or relative `HOME`, a directory that cannot be created or a suite
/// that cannot be opened is a fatal startup error; it never falls back to `.standard`.
public struct PreferenceIsolation: @unchecked Sendable {

    // MARK: - Types

    /// Where the preferences live.
    public enum Mode: Equatable, Sendable {
        /// `UserDefaults.standard`, the shipped identity only.
        case production
        /// An absolute-path suite; the associated value is the suite name (the file is `<name>.plist`).
        case isolated(suiteName: String)
    }

    /// Why an isolated identity cannot be resolved.
    public enum ResolutionError: Error, Equatable, CustomStringConvertible, Sendable {
        case missingHome
        case relativeHome(String)
        case invalidBundleIdentifier(String)
        case directoryCreationFailed(path: String, reason: String)
        case suiteUnavailable(String)

        public var description: String {
            switch self {
            case .missingHome:
                "Isolated preferences require an absolute HOME, but HOME is not set."
            case .relativeHome(let home):
                "Isolated preferences require an absolute HOME, but HOME is '\(home)'."
            case .invalidBundleIdentifier(let identifier):
                "The bundle identifier '\(identifier)' cannot name an isolated preferences directory."
            case .directoryCreationFailed(let path, let reason):
                "Could not create the isolated preferences directory \(path): \(reason)"
            case .suiteUnavailable(let name):
                "Could not open the isolated preferences suite \(name)."
            }
        }
    }

    // MARK: - Constants

    /// The only identity that uses `UserDefaults.standard`. The CI guard asserts it equals the app
    /// target's `PRODUCT_BUNDLE_IDENTIFIER`.
    public static let productionBundleIdentifier = "dev.harflow.mac"

    /// The directory name used when the process has no bundle identifier.
    public static let unbundledName = "unbundled"

    /// The suite file's base name inside the identity's directory.
    public static let suiteFileName = "isolated-preferences"

    // MARK: - State

    /// The decision for this process.
    public let mode: Mode
    /// The store every consumer must use: `.standard` in production, the isolated suite otherwise.
    public let defaults: UserDefaults

    /// Whether this process keeps its preferences out of `UserDefaults.standard`.
    public var isIsolated: Bool { mode != .production }

    private init(mode: Mode, defaults: UserDefaults) {
        self.mode = mode
        self.defaults = defaults
    }

    // MARK: - Process decision

    /// The process-wide decision, resolved lazily from the main bundle and the process environment and
    /// written once. A resolution failure for an isolated identity terminates the process.
    public static let current: PreferenceIsolation = {
        do {
            return try resolve(bundleIdentifier: Bundle.main.bundleIdentifier, environment: ProcessInfo.processInfo.environment)
        } catch {
            fatalError("Harflow cannot start: \(error)")
        }
    }()

    // MARK: - Resolution

    /// The pure part of the decision: the mode for an identity, with no file-system access.
    /// - Parameters:
    ///   - bundleIdentifier: The main bundle identifier, or `nil` when there is none.
    ///   - environment: The process environment; only `HOME` is read.
    public static func decide(bundleIdentifier: String?, environment: [String: String]) throws -> Mode {
        if bundleIdentifier == productionBundleIdentifier { return .production }
        guard let home = environment["HOME"], !home.isEmpty else { throw ResolutionError.missingHome }
        guard home.hasPrefix("/") else { throw ResolutionError.relativeHome(home) }
        let name = bundleIdentifier ?? unbundledName
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            throw ResolutionError.invalidBundleIdentifier(name)
        }
        let suite = URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent(suiteFileName, isDirectory: false)
            .path
        return .isolated(suiteName: suite)
    }

    /// Decides the mode and, for an isolated identity, creates the private (0700) directory and opens the suite.
    public static func resolve(
        bundleIdentifier: String?, environment: [String: String], fileManager: FileManager = .default
    ) throws -> PreferenceIsolation {
        let mode = try decide(bundleIdentifier: bundleIdentifier, environment: environment)
        switch mode {
        case .production:
            return PreferenceIsolation(mode: mode, defaults: .standard)
        case .isolated(let suiteName):
            let directory = URL(fileURLWithPath: suiteName).deletingLastPathComponent()
            do {
                try fileManager.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw ResolutionError.directoryCreationFailed(path: directory.path, reason: error.localizedDescription)
            }
            guard let suite = UserDefaults(suiteName: suiteName) else { throw ResolutionError.suiteUnavailable(suiteName) }
            return PreferenceIsolation(mode: mode, defaults: suite)
        }
    }

    // MARK: - Window restoration

    /// The argument-domain overrides an isolated identity adds so AppKit neither restores nor records windows.
    public static let isolatedArgumentOverrides: [String: Bool] = [
        "ApplePersistenceIgnoreState": true,
        "NSQuitAlwaysKeepsWindows": false
    ]

    /// Merges the isolated overrides into a defaults object's argument domain without replacing it.
    /// Does nothing for the production identity.
    public func applyRestorationSettings(to target: UserDefaults = .standard) {
        guard isIsolated else { return }
        var domain = target.volatileDomain(forName: UserDefaults.argumentDomain)
        for (key, value) in Self.isolatedArgumentOverrides { domain[key] = value }
        target.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }
}
