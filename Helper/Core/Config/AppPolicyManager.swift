//
// --------------------------------------------------------------------------
// AppPolicyManager.swift
// Created for Mac Mouse Fix (https://github.com/noah-nuebling/mac-mouse-fix)
// Licensed under the MMF License (https://github.com/noah-nuebling/mac-mouse-fix/blob/master/License)
// --------------------------------------------------------------------------
//

import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import Darwin

/// Thread-safe snapshot exposed to `MenuBarItem` on the main thread without blocking on `IOThread`.
struct MenuBarAppPolicySnapshot {
    let identity: AppIdentity?
    let displayName: String?
    let icon: NSImage?
    let buttonsEnabled: Bool
    let scrollEnabled: Bool
    let isSelfApp: Bool
}

/// Fast non-AppKit window-under-cursor PID resolver.
/// Uses SkyLight `SLSFindWindowByGeometry` + `SLSConnectionGetPID` (benchmarked: ~23 µs p50, ~148 µs p99,
/// accurately skips Dock/IME hit-transparent overlays), with a `CGWindowListCopyWindowInfo` `layer == 0`
/// fallback if those symbols are ever unavailable.
private final class WindowUnderCursorResolver {

    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias FindWindowFn = @convention(c) (
        Int32, Int32, Int32, Int32,
        UnsafePointer<CGPoint>,
        UnsafeMutablePointer<CGPoint>,
        UnsafeMutablePointer<UInt32>,
        UnsafeMutablePointer<Int32>
    ) -> Int32
    private typealias ConnectionPIDFn = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> Int32

    private let skyHandle: UnsafeMutableRawPointer?
    private let slsMainConn: MainConnFn?
    private let slsFindWindow: FindWindowFn?
    private let slsConnPID: ConnectionPIDFn?
    private let mainCID: Int32

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY)
        self.skyHandle = handle
        var mainConn: MainConnFn?
        var findWin: FindWindowFn?
        var connPID: ConnectionPIDFn?
        if let h = handle {
            if let sym = dlsym(h, "SLSMainConnectionID") {
                mainConn = unsafeBitCast(sym, to: MainConnFn.self)
            }
            if let sym = dlsym(h, "SLSFindWindowByGeometry") {
                findWin = unsafeBitCast(sym, to: FindWindowFn.self)
            }
            if let sym = dlsym(h, "SLSConnectionGetPID") {
                connPID = unsafeBitCast(sym, to: ConnectionPIDFn.self)
            }
        }
        self.slsMainConn = mainConn
        self.slsFindWindow = findWin
        self.slsConnPID = connPID
        self.mainCID = mainConn?() ?? 0
    }

    func ownerPID(at quartzPoint: CGPoint) -> pid_t {
        if let findWin = slsFindWindow, let connPID = slsConnPID, mainCID != 0 {
            var pt = quartzPoint
            var localPt = CGPoint.zero
            var wid: UInt32 = 0
            var outCid: Int32 = 0
            let err = findWin(mainCID, 0, 1, 0, &pt, &localPt, &wid, &outCid)
            if err == 0 && outCid != 0 {
                var pid: pid_t = 0
                if connPID(outCid, &pid) == 0 && pid > 0 {
                    return pid
                }
            }
        }
        return fallbackCGWindowListOwnerPID(at: quartzPoint)
    }

    private func fallbackCGWindowListOwnerPID(at quartzPoint: CGPoint) -> pid_t {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return 0
        }
        for info in infoList {
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0 else { continue }
            guard let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha > 0.0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            if rect.contains(quartzPoint), let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0 {
                return pid
            }
        }
        return 0
    }
}

/// Helper-side runtime coordinator for per-application Buttons (focus-targeted)
/// and Scrolling (pointer-targeted) blocklist/allowlist policies.
@objc class AppPolicyManager: NSObject {

    @objc static let shared = AppPolicyManager()

    // MARK: - IOThread-owned state

    private var policiesConfig: AppPoliciesConfig = .empty
    private var compiledPolicy: CompiledAppPolicy = .defaultAllowAll

    private var frontmostPID: pid_t = 0
    private var frontmostIdentity: AppIdentity? = nil
    private var buttonsEnabledForFrontmost: Bool = true

    private let windowResolver = WindowUnderCursorResolver()
    private var workspaceGeneration: UInt64 = 0
    private var pidIdentityCache: [pid_t: AppIdentity] = [:]
    private static let maxPIDCacheSize = 128

    private struct PointerScrollCacheEntry {
        var valid: Bool = false
        var point: CGPoint = .zero
        var pid: pid_t = 0
        var decision: Bool = true
        var timestamp: CFTimeInterval = 0
        var generation: UInt64 = 0
    }
    private var pointerScrollCache = PointerScrollCacheEntry()
    private static let pointerCacheRadius: CGFloat = 2.0
    private static let pointerCacheTTL: CFTimeInterval = 0.15

    // MARK: - Main-thread-readable snapshot (protected by unfair lock)

    private var snapshotLock = os_unfair_lock()
    private var menuBarSnapshot = MenuBarAppPolicySnapshot(
        identity: nil,
        displayName: nil,
        icon: nil,
        buttonsEnabled: true,
        scrollEnabled: true,
        isSelfApp: false
    )
    private var observersInstalled = false
    private var workspaceObservers: [NSObjectProtocol] = []

    // MARK: - Lifecycle

    /// Called during `AccessibilityCheck.m` startup on main thread before `IOThread` starts.
    @objc func load_Manual() {
        installWorkspaceObservers()
        let initialApp = NSWorkspace.shared.frontmostApplication
        let initialPID = initialApp?.processIdentifier ?? 0
        let initialIdentity = AppIdentity(runningApplication: initialApp)
        applyFrontmostChange(pid: initialPID, identity: initialIdentity, notifySwitchMaster: false)
    }

    private func installWorkspaceObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true

        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                    ?? NSWorkspace.shared.frontmostApplication
                self?.pushFrontmostFromMain(app, bumpGeneration: true)
            },
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                let terminated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let terminatedPID = terminated?.processIdentifier ?? 0
                let replacement = NSWorkspace.shared.frontmostApplication
                let replacementPID = replacement?.processIdentifier ?? 0
                let replacementIdentity = AppIdentity(runningApplication: replacement)
                mfrun(IOThread.runLoop()) {
                    if terminatedPID > 0 {
                        self.pidIdentityCache.removeValue(forKey: terminatedPID)
                        self.workspaceGeneration &+= 1
                        self.pointerScrollCache.valid = false
                        if terminatedPID == self.frontmostPID {
                            self.applyFrontmostChange(pid: replacementPID, identity: replacementIdentity, notifySwitchMaster: true)
                        }
                    }
                }
            },
            center.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.pushFrontmostFromMain(NSWorkspace.shared.frontmostApplication, bumpGeneration: true)
            },
            center.addObserver(
                forName: NSWorkspace.sessionDidBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.pushFrontmostFromMain(NSWorkspace.shared.frontmostApplication, bumpGeneration: true)
            },
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.pushFrontmostFromMain(NSWorkspace.shared.frontmostApplication, bumpGeneration: true)
            },
            center.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.pushClearedFromMain()
            },
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.pushClearedFromMain()
            },
        ]
    }

    private func pushFrontmostFromMain(_ app: NSRunningApplication?, bumpGeneration: Bool) {
        let pid = app?.processIdentifier ?? 0
        let identity = AppIdentity(runningApplication: app)
        mfrun(IOThread.runLoop()) {
            if bumpGeneration {
                self.workspaceGeneration &+= 1
                self.pointerScrollCache.valid = false
            }
            self.applyFrontmostChange(pid: pid, identity: identity, notifySwitchMaster: true)
        }
    }

    private func pushClearedFromMain() {
        mfrun(IOThread.runLoop()) {
            self.workspaceGeneration &+= 1
            self.pointerScrollCache.valid = false
            self.applyFrontmostChange(pid: 0, identity: nil, notifySwitchMaster: true)
        }
    }

    // MARK: - Config Reload (IOThread)

    @objc func reload() {
        assertRunLoop(IOThread.runLoop())

        let rawDict = config(kMFConfigKeyAppPolicies) as? NSDictionary
        policiesConfig = AppPoliciesConfig.from(plistDict: rawDict)
        compiledPolicy = CompiledAppPolicy(config: policiesConfig)

        pointerScrollCache.valid = false

        let prevButtonsEnabled = buttonsEnabledForFrontmost
        buttonsEnabledForFrontmost = compiledPolicy.isButtonsEnabled(
            for: frontmostIdentity,
            globalKillSwitch: false,
            addModeEnabled: false
        )

        if prevButtonsEnabled && !buttonsEnabledForFrontmost && !Remap.addModeIsEnabled {
            Buttons.handleButtonsDisabledByAppPolicy()
        }

        publishMenuBarSnapshot()
        SwitchMaster_AppPolicyChanged(buttonsEnabledForFrontmost, compiledPolicy.constantScrollDecision == false)
    }

    // MARK: - Focus-Targeted Buttons Policy (IOThread)

    @objc var isButtonsEnabledForFrontmostApp: Bool {
        assertRunLoop(IOThread.runLoop())
        if Remap.addModeIsEnabled { return true }
        return buttonsEnabledForFrontmost
    }

    private func applyFrontmostChange(pid: pid_t, identity: AppIdentity?, notifySwitchMaster: Bool) {
        let identityChanged = (pid != frontmostPID || identity != frontmostIdentity)
        frontmostPID = pid
        frontmostIdentity = identity

        if pid > 0, let identity {
            cacheIdentity(identity, for: pid)
        }

        let prevButtonsEnabled = buttonsEnabledForFrontmost
        buttonsEnabledForFrontmost = compiledPolicy.isButtonsEnabled(
            for: frontmostIdentity,
            globalKillSwitch: false,
            addModeEnabled: false
        )

        if prevButtonsEnabled && !buttonsEnabledForFrontmost && !Remap.addModeIsEnabled {
            Buttons.handleButtonsDisabledByAppPolicy()
        }

        if identityChanged || prevButtonsEnabled != buttonsEnabledForFrontmost {
            publishMenuBarSnapshot()
        }

        if notifySwitchMaster {
            SwitchMaster_AppPolicyChanged(buttonsEnabledForFrontmost, compiledPolicy.constantScrollDecision == false)
        }
    }

    // MARK: - Pointer-Targeted Scrolling Policy (IOThread)

    @objc func isScrollEnabled(forEvent event: CGEvent) -> Bool {
        assertRunLoop(IOThread.runLoop())

        if Remap.addModeIsEnabled { return true }

        // Fast Path 0: constant decision (0 µs, zero IPC)
        if let constant = compiledPolicy.constantScrollDecision {
            return constant
        }

        // Fast Path 1: spatial + temporal + generation cache
        let point = event.location
        let now = CACurrentMediaTime()
        if pointerScrollCache.valid &&
            pointerScrollCache.generation == workspaceGeneration &&
            (now - pointerScrollCache.timestamp) < Self.pointerCacheTTL &&
            abs(point.x - pointerScrollCache.point.x) <= Self.pointerCacheRadius &&
            abs(point.y - pointerScrollCache.point.y) <= Self.pointerCacheRadius {
            return pointerScrollCache.decision
        }

        // Cache miss: SkyLight hit-test + cached PID -> AppIdentity lookup
        let pid = windowResolver.ownerPID(at: point)
        let identity = resolveIdentity(for: pid) ?? frontmostIdentity
        let decision = compiledPolicy.isScrollEnabled(
            for: identity,
            globalKillSwitch: false,
            addModeEnabled: false
        )

        pointerScrollCache = PointerScrollCacheEntry(
            valid: true,
            point: point,
            pid: pid,
            decision: decision,
            timestamp: now,
            generation: workspaceGeneration
        )
        return decision
    }

    private func resolveIdentity(for pid: pid_t) -> AppIdentity? {
        guard pid > 0 else { return nil }
        if let cached = pidIdentityCache[pid] {
            return cached
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              let identity = AppIdentity(runningApplication: app) else {
            return nil
        }
        cacheIdentity(identity, for: pid)
        return identity
    }

    private func cacheIdentity(_ identity: AppIdentity, for pid: pid_t) {
        if pidIdentityCache.count >= Self.maxPIDCacheSize {
            pidIdentityCache.removeAll(keepingCapacity: true)
        }
        pidIdentityCache[pid] = identity
    }

    // MARK: - MenuBarItem Integration

    private func publishMenuBarSnapshot() {
        let identity = frontmostIdentity
        let isSelf = (identity?.bundleIdentifier == kMFBundleIDApp || identity?.bundleIdentifier == kMFBundleIDHelper)
        let scrollEnabled = compiledPolicy.isScrollEnabled(
            for: identity,
            globalKillSwitch: false,
            addModeEnabled: false
        )
        let name: String? = identity?.displayName ?? identity?.canonicalPath.map {
            let last = ($0 as NSString).lastPathComponent
            return last.replacingOccurrences(of: ".app", with: "", options: [.caseInsensitive, .anchored, .backwards])
        }
        let icon: NSImage? = identity?.canonicalPath.flatMap { path in
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 16, height: 16)
            return img
        }
        let snap = MenuBarAppPolicySnapshot(
            identity: identity,
            displayName: name,
            icon: icon,
            buttonsEnabled: buttonsEnabledForFrontmost,
            scrollEnabled: scrollEnabled,
            isSelfApp: isSelf
        )
        os_unfair_lock_lock(&snapshotLock)
        menuBarSnapshot = snap
        os_unfair_lock_unlock(&snapshotLock)
    }

    func currentMenuBarSnapshot() -> MenuBarAppPolicySnapshot {
        os_unfair_lock_lock(&snapshotLock)
        defer { os_unfair_lock_unlock(&snapshotLock) }
        return menuBarSnapshot
    }

    func toggleDomainForCurrentFrontmostApp(domain: AppPolicyDomain, targetEnabled: Bool) {
        let snap = currentMenuBarSnapshot()
        guard let identity = snap.identity, !snap.isSelfApp, identity.canonicalPath != nil else { return }
        mfrun(IOThread.runLoop()) {
            let rawDict = config(kMFConfigKeyAppPolicies) as? NSDictionary
            var updated = AppPoliciesConfig.from(plistDict: rawDict)
            let listMode = (domain == .buttons) ? updated.buttonListMode : updated.scrollListMode
            let mode = CompiledAppPolicy.modeForToggle(enabled: targetEnabled, listMode: listMode)
            updated.upsert(identity: identity, domain: domain, mode: mode)
            setConfig(kMFConfigKeyAppPolicies, updated.toPlistDict())
            commitConfig()
        }
    }
}
