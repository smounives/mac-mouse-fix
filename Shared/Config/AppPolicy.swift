//
// --------------------------------------------------------------------------
// AppPolicy.swift
// Created for Mac Mouse Fix (https://github.com/noah-nuebling/mac-mouse-fix)
// Licensed under the MMF License (https://github.com/noah-nuebling/mac-mouse-fix/blob/master/License)
// --------------------------------------------------------------------------
//

import Foundation
import AppKit

/// Default policy for a single input domain when an application has no explicit override (`inherit`).
@objc enum AppPolicyListMode: Int, CaseIterable {
    /// Default-Allow: all apps enabled unless explicitly set to `.disabled`.
    case blocklist = 0
    /// Default-Deny: all apps disabled unless explicitly set to `.enabled`.
    case allowlist = 1

    var stringValue: String {
        switch self {
        case .blocklist: return "blocklist"
        case .allowlist: return "allowlist"
        }
    }

    static func from(string: String?) -> AppPolicyListMode {
        switch string?.lowercased() {
        case "allowlist": return .allowlist
        case "blocklist": return .blocklist
        default: return .blocklist
        }
    }
}

/// Extensible per-application policy mode for a single domain (Buttons or Scrolling).
/// Unknown future raw values (e.g. `"custom"`) are preserved faithfully on round-trip serialization.
struct AppDomainPolicyMode: Equatable, Hashable {
    static let inherit = AppDomainPolicyMode(rawValue: "inherit")
    static let enabled = AppDomainPolicyMode(rawValue: "enabled")
    static let disabled = AppDomainPolicyMode(rawValue: "disabled")

    let rawValue: String

    init(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawValue = trimmed.isEmpty ? "inherit" : trimmed
    }

    static func from(any value: Any?) -> AppDomainPolicyMode {
        guard let str = value as? String else { return .inherit }
        return AppDomainPolicyMode(rawValue: str)
    }

    var isKnownToggleMode: Bool {
        return self == .inherit || self == .enabled || self == .disabled
    }
}

/// Canonicalized application identity used for matching running processes and event targets.
/// Precedence in `CompiledAppPolicy.match(_:)`:
///   1. exact `bundlePath`
///   2. exact `executablePath`
///   3. unique unambiguous `bundleIdentifier`
struct AppIdentity: Equatable, Hashable {
    let bundlePath: String?
    let executablePath: String?
    let bundleIdentifier: String?
    let displayName: String?

    init(
        bundlePath: String? = nil,
        executablePath: String? = nil,
        bundleIdentifier: String? = nil,
        displayName: String? = nil
    ) {
        self.bundlePath = AppPolicyPath.normalize(bundlePath)
        self.executablePath = AppPolicyPath.normalize(executablePath)
        let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bundleIdentifier = (bid?.isEmpty == false) ? bid : nil
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = (name?.isEmpty == false) ? name : nil
    }

    init?(runningApplication: NSRunningApplication?) {
        guard let app = runningApplication else { return nil }
        let bundlePath = app.bundleURL?.path
        let executablePath = app.executableURL?.path
        let bundleID = app.bundleIdentifier
        if bundlePath == nil && executablePath == nil && (bundleID == nil || bundleID!.isEmpty) {
            return nil
        }
        self.init(
            bundlePath: bundlePath,
            executablePath: executablePath,
            bundleIdentifier: bundleID,
            displayName: app.localizedName
        )
    }

    /// Canonical primary key for storing an entry in `AppPolicies.applications`.
    /// Prefers `.app` bundle path when present; falls back to executable path for standalone binaries/games.
    var canonicalPath: String? {
        if let bundlePath, !bundlePath.isEmpty {
            return bundlePath
        }
        if let executablePath, !executablePath.isEmpty {
            return executablePath
        }
        return nil
    }

    static func from(fileURL: URL) -> AppIdentity? {
        let path = AppPolicyPath.normalize(fileURL.path)
        guard let path else { return nil }
        if let bundle = Bundle(path: path), bundle.bundleIdentifier != nil || path.lowercased().hasSuffix(".app") {
            let name = FileManager.default.displayName(atPath: path)
                .replacingOccurrences(of: ".app", with: "", options: [.caseInsensitive, .anchored, .backwards])
            return AppIdentity(
                bundlePath: path,
                executablePath: bundle.executableURL?.path,
                bundleIdentifier: bundle.bundleIdentifier,
                displayName: name
            )
        } else {
            let name = fileURL.lastPathComponent
            return AppIdentity(
                bundlePath: nil,
                executablePath: path,
                bundleIdentifier: nil,
                displayName: name
            )
        }
    }
}

enum AppPolicyPath {
    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var standardized = (trimmed as NSString).standardizingPath
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized.isEmpty ? nil : standardized
    }
}

/// Persisted per-application entry under `AppPolicies.applications`.
/// Preserves unknown future keys in `extraFields` across plist round-trips.
struct AppPolicyEntry: Equatable {
    static func == (lhs: AppPolicyEntry, rhs: AppPolicyEntry) -> Bool {
        return lhs.path == rhs.path &&
            lhs.bundleIdentifier == rhs.bundleIdentifier &&
            lhs.displayName == rhs.displayName &&
            lhs.scrollMode == rhs.scrollMode &&
            lhs.buttonMode == rhs.buttonMode &&
            NSDictionary(dictionary: lhs.extraFields).isEqual(to: rhs.extraFields)
    }

    let path: String
    var bundleIdentifier: String?
    var displayName: String?
    var scrollMode: AppDomainPolicyMode
    var buttonMode: AppDomainPolicyMode
    var extraFields: [String: Any]

    private static let knownKeys: Set<String> = [
        "path", "bundleIdentifier", "displayName", "scrollMode", "buttonMode"
    ]

    init(
        path: String,
        bundleIdentifier: String? = nil,
        displayName: String? = nil,
        scrollMode: AppDomainPolicyMode = .inherit,
        buttonMode: AppDomainPolicyMode = .inherit,
        extraFields: [String: Any] = [:]
    ) {
        self.path = AppPolicyPath.normalize(path) ?? path
        let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bundleIdentifier = (bid?.isEmpty == false) ? bid : nil
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = (name?.isEmpty == false) ? name : nil
        self.scrollMode = scrollMode
        self.buttonMode = buttonMode
        self.extraFields = extraFields
    }

    static func from(plistDict: NSDictionary) -> AppPolicyEntry? {
        guard let rawPath = plistDict["path"] as? String,
              let normalizedPath = AppPolicyPath.normalize(rawPath) else {
            return nil
        }
        let bundleID = plistDict["bundleIdentifier"] as? String
        let displayName = plistDict["displayName"] as? String
        let scrollMode = AppDomainPolicyMode.from(any: plistDict["scrollMode"])
        let buttonMode = AppDomainPolicyMode.from(any: plistDict["buttonMode"])

        var extras: [String: Any] = [:]
        for (rawKey, value) in plistDict {
            guard let key = rawKey as? String, !knownKeys.contains(key) else { continue }
            extras[key] = value
        }

        return AppPolicyEntry(
            path: normalizedPath,
            bundleIdentifier: bundleID,
            displayName: displayName,
            scrollMode: scrollMode,
            buttonMode: buttonMode,
            extraFields: extras
        )
    }

    func toPlistDict() -> NSMutableDictionary {
        let dict = NSMutableDictionary()
        for (k, v) in extraFields {
            dict[k] = v
        }
        dict["path"] = path
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            dict["bundleIdentifier"] = bundleIdentifier
        }
        if let displayName, !displayName.isEmpty {
            dict["displayName"] = displayName
        }
        dict["scrollMode"] = scrollMode.rawValue
        dict["buttonMode"] = buttonMode.rawValue
        return dict
    }

    func resolvedDisplayName() -> String {
        if let displayName, !displayName.isEmpty {
            return displayName
        }
        if FileManager.default.fileExists(atPath: path) {
            let name = FileManager.default.displayName(atPath: path)
            return name.replacingOccurrences(of: ".app", with: "", options: [.caseInsensitive, .anchored, .backwards])
        }
        let last = (path as NSString).lastPathComponent
        return last.replacingOccurrences(of: ".app", with: "", options: [.caseInsensitive, .anchored, .backwards])
    }
}

/// Top-level persisted structure stored under `config.plist["AppPolicies"]`.
struct AppPoliciesConfig: Equatable {
    static let currentSchemaVersion = 1

    static func == (lhs: AppPoliciesConfig, rhs: AppPoliciesConfig) -> Bool {
        return lhs.schemaVersion == rhs.schemaVersion &&
            lhs.scrollListMode == rhs.scrollListMode &&
            lhs.buttonListMode == rhs.buttonListMode &&
            lhs.applications == rhs.applications &&
            (lhs.preservedUnknownApplications as NSArray).isEqual(to: rhs.preservedUnknownApplications) &&
            NSDictionary(dictionary: lhs.extraTopLevelFields).isEqual(to: rhs.extraTopLevelFields)
    }

    var schemaVersion: Int
    var scrollListMode: AppPolicyListMode
    var buttonListMode: AppPolicyListMode
    var applications: [AppPolicyEntry]
    var preservedUnknownApplications: [Any]
    var extraTopLevelFields: [String: Any]

    private static let knownKeys: Set<String> = [
        "schemaVersion", "scrollListMode", "buttonListMode", "applications"
    ]

    init(
        schemaVersion: Int = AppPoliciesConfig.currentSchemaVersion,
        scrollListMode: AppPolicyListMode = .blocklist,
        buttonListMode: AppPolicyListMode = .blocklist,
        applications: [AppPolicyEntry] = [],
        preservedUnknownApplications: [Any] = [],
        extraTopLevelFields: [String: Any] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.scrollListMode = scrollListMode
        self.buttonListMode = buttonListMode
        self.applications = applications
        self.preservedUnknownApplications = preservedUnknownApplications
        self.extraTopLevelFields = extraTopLevelFields
    }

    static let empty = AppPoliciesConfig()

    static func from(plistDict: NSDictionary?) -> AppPoliciesConfig {
        guard let dict = plistDict else { return .empty }

        let version = (dict["schemaVersion"] as? NSNumber)?.intValue ?? currentSchemaVersion
        let scrollListMode = AppPolicyListMode.from(string: dict["scrollListMode"] as? String)
        let buttonListMode = AppPolicyListMode.from(string: dict["buttonListMode"] as? String)

        var apps: [AppPolicyEntry] = []
        var unknowns: [Any] = []
        var seenPaths: Set<String> = []

        if let rawApps = dict["applications"] as? NSArray {
            for element in rawApps {
                guard let entryDict = element as? NSDictionary,
                      let entry = AppPolicyEntry.from(plistDict: entryDict) else {
                    unknowns.append(element)
                    continue
                }
                if seenPaths.contains(entry.path) {
                    continue
                }
                seenPaths.insert(entry.path)
                apps.append(entry)
            }
        }

        var extras: [String: Any] = [:]
        for (rawKey, value) in dict {
            guard let key = rawKey as? String, !knownKeys.contains(key) else { continue }
            extras[key] = value
        }

        return AppPoliciesConfig(
            schemaVersion: version,
            scrollListMode: scrollListMode,
            buttonListMode: buttonListMode,
            applications: apps,
            preservedUnknownApplications: unknowns,
            extraTopLevelFields: extras
        )
    }

    func toPlistDict() -> NSMutableDictionary {
        let dict = NSMutableDictionary()
        for (k, v) in extraTopLevelFields {
            dict[k] = v
        }
        dict["schemaVersion"] = max(schemaVersion, Self.currentSchemaVersion)
        dict["scrollListMode"] = scrollListMode.stringValue
        dict["buttonListMode"] = buttonListMode.stringValue

        let arr = NSMutableArray(capacity: applications.count + preservedUnknownApplications.count)
        for app in applications {
            arr.add(app.toPlistDict())
        }
        for unknown in preservedUnknownApplications {
            arr.add(unknown)
        }
        dict["applications"] = arr
        return dict
    }

    /// Ensures an entry exists for `identity` and updates its mode for the given domain only.
    mutating func upsert(
        identity: AppIdentity,
        domain: AppPolicyDomain,
        mode: AppDomainPolicyMode
    ) {
        guard let canonicalPath = identity.canonicalPath else { return }
        if let idx = findIndex(for: identity) {
            switch domain {
            case .buttons: applications[idx].buttonMode = mode
            case .scrolling: applications[idx].scrollMode = mode
            }
            if applications[idx].bundleIdentifier == nil, let bid = identity.bundleIdentifier {
                applications[idx].bundleIdentifier = bid
            }
            if applications[idx].displayName == nil, let name = identity.displayName {
                applications[idx].displayName = name
            }
        } else {
            let entry = AppPolicyEntry(
                path: canonicalPath,
                bundleIdentifier: identity.bundleIdentifier,
                displayName: identity.displayName,
                scrollMode: domain == .scrolling ? mode : .inherit,
                buttonMode: domain == .buttons ? mode : .inherit
            )
            applications.append(entry)
        }
    }

    func findIndex(for identity: AppIdentity) -> Int? {
        if let bp = identity.bundlePath,
           let idx = applications.firstIndex(where: { $0.path == bp }) {
            return idx
        }
        if let ep = identity.executablePath,
           let idx = applications.firstIndex(where: { $0.path == ep }) {
            return idx
        }
        if let bid = identity.bundleIdentifier, !bid.isEmpty {
            let matches = applications.enumerated().filter { $0.element.bundleIdentifier == bid }
            if matches.count == 1 {
                return matches[0].offset
            }
        }
        return nil
    }
}

enum AppPolicyDomain: Int {
    case buttons = 0
    case scrolling = 1
}

/// Precompiled, immutable Policy Decision Point (PDP) consumed on the IOThread hot path.
/// Zero locks, zero IPC, O(1) lookup, deterministic precedence.
struct CompiledAppPolicy {
    let scrollListMode: AppPolicyListMode
    let buttonListMode: AppPolicyListMode
    let byPath: [String: AppPolicyEntry]
    let byUniqueBundleID: [String: AppPolicyEntry]

    /// Non-nil when the scrolling decision is identical for ALL windows regardless of cursor location.
    /// Allows the hot path to skip window-under-cursor lookup entirely (0 µs).
    let constantScrollDecision: Bool?

    /// Non-nil when the buttons decision is identical for ALL foreground apps.
    let constantButtonDecision: Bool?

    static let defaultAllowAll = CompiledAppPolicy(config: .empty)

    init(config: AppPoliciesConfig) {
        self.scrollListMode = config.scrollListMode
        self.buttonListMode = config.buttonListMode

        var pathMap: [String: AppPolicyEntry] = [:]
        pathMap.reserveCapacity(config.applications.count)
        var bundleCounts: [String: Int] = [:]
        var hasScrollDisable = false
        var hasScrollEnable = false
        var hasButtonDisable = false
        var hasButtonEnable = false

        for entry in config.applications {
            pathMap[entry.path] = entry
            if let bid = entry.bundleIdentifier, !bid.isEmpty {
                bundleCounts[bid, default: 0] += 1
            }
            if entry.scrollMode == .disabled { hasScrollDisable = true }
            if entry.scrollMode == .enabled { hasScrollEnable = true }
            if entry.buttonMode == .disabled { hasButtonDisable = true }
            if entry.buttonMode == .enabled { hasButtonEnable = true }
        }

        var uniqueBundleMap: [String: AppPolicyEntry] = [:]
        for entry in config.applications {
            if let bid = entry.bundleIdentifier, !bid.isEmpty, bundleCounts[bid] == 1 {
                uniqueBundleMap[bid] = entry
            }
        }

        self.byPath = pathMap
        self.byUniqueBundleID = uniqueBundleMap

        switch config.scrollListMode {
        case .blocklist:
            self.constantScrollDecision = hasScrollDisable ? nil : true
        case .allowlist:
            self.constantScrollDecision = hasScrollEnable ? nil : false
        }

        switch config.buttonListMode {
        case .blocklist:
            self.constantButtonDecision = hasButtonDisable ? nil : true
        case .allowlist:
            self.constantButtonDecision = hasButtonEnable ? nil : false
        }
    }

    /// Precedence: exact `bundlePath` -> exact `executablePath` -> unique unambiguous `bundleIdentifier`.
    func match(_ identity: AppIdentity?) -> AppPolicyEntry? {
        guard let identity else { return nil }
        if let bundlePath = identity.bundlePath, let entry = byPath[bundlePath] {
            return entry
        }
        if let executablePath = identity.executablePath, let entry = byPath[executablePath] {
            return entry
        }
        if let bundleID = identity.bundleIdentifier, !bundleID.isEmpty,
           let entry = byUniqueBundleID[bundleID] {
            return entry
        }
        return nil
    }

    func isButtonsEnabled(
        for identity: AppIdentity?,
        globalKillSwitch: Bool = false,
        addModeEnabled: Bool = false
    ) -> Bool {
        if addModeEnabled { return true }
        if globalKillSwitch { return false }
        let mode = match(identity)?.buttonMode ?? .inherit
        return Self.evaluate(listMode: buttonListMode, entryMode: mode)
    }

    func isScrollEnabled(
        for identity: AppIdentity?,
        globalKillSwitch: Bool = false,
        addModeEnabled: Bool = false
    ) -> Bool {
        if addModeEnabled { return true }
        if globalKillSwitch { return false }
        let mode = match(identity)?.scrollMode ?? .inherit
        return Self.evaluate(listMode: scrollListMode, entryMode: mode)
    }

    static func evaluate(listMode: AppPolicyListMode, entryMode: AppDomainPolicyMode) -> Bool {
        switch listMode {
        case .blocklist:
            return entryMode != .disabled
        case .allowlist:
            return entryMode == .enabled
        }
    }

    /// Maps a UI checkbox/toggle state into the canonical per-domain mode for the active list mode.
    /// Ensures zero cross-domain bleed when switching the other domain between blocklist and allowlist.
    static func modeForToggle(enabled: Bool, listMode: AppPolicyListMode) -> AppDomainPolicyMode {
        switch listMode {
        case .blocklist:
            return enabled ? .inherit : .disabled
        case .allowlist:
            return enabled ? .enabled : .inherit
        }
    }
}

/// Pure tracker for in-flight captured button presses so cross-application switches
/// cleanly drain matching `mouseUp` events without leaking orphan releases or stalling taps.
struct ButtonInFlightTracker {
    private(set) var capturedButtons: Set<Int> = []

    var isEmpty: Bool {
        return capturedButtons.isEmpty
    }

    mutating func recordCapturedDown(button: Int) {
        capturedButtons.insert(button)
    }

    /// Returns `true` if this release belongs to a previously captured press and should be drained.
    mutating func consumeIfCaptured(button: Int) -> Bool {
        return capturedButtons.remove(button) != nil
    }

    mutating func reset() {
        capturedButtons.removeAll()
    }
}
