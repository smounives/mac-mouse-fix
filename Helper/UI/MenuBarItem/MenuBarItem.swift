//
// --------------------------------------------------------------------------
// MenuBarItem.swift
// Created for Mac Mouse Fix (https://github.com/noah-nuebling/mac-mouse-fix)
// Created by Noah Nuebling in 2022
// Licensed under the MMF License (https://github.com/noah-nuebling/mac-mouse-fix/blob/master/License)
// --------------------------------------------------------------------------
//

/// This uses non-reactive state management. It's so complicated even for this simple example!

/**
 Also see:
 https://github.com/noah-nuebling/mac-mouse-fix/issues/190
 
 */

import Foundation

@objc class MenuBarItem: NSObject, NSMenuDelegate {
    
    // MARK: Vars and outlets
    
    var topLevelObjects: NSArray? = []
    static var instance: MenuBarItem? = nil
    
    var statusItem: NSStatusItem? = nil
    @IBOutlet var menu: NSMenu!
    
    @IBOutlet weak var scrollEnabledItem: NSMenuItem!
    @IBOutlet weak var buttonsEnabledItem: NSMenuItem!
    
    @IBOutlet weak var appCompatItem: NSMenuItem!
    @IBOutlet var appCompatView: NSView!
    
    @IBOutlet weak var appCompatHintItem: NSMenuItem!
    @IBOutlet var appCompatHintView: NSView!
    
    private var currentAppSeparator: NSMenuItem?
    private var currentAppHeaderItem: NSMenuItem?
    private var currentAppButtonsItem: NSMenuItem?
    private var currentAppScrollItem: NSMenuItem?
    
    // MARK: Init
    
    @objc static func load_Manual() {
        assertRunLoop(CFRunLoopGetMain())
        instance = MenuBarItem()
        Bundle.main.loadNibNamed(NSNib.Name("MenuBarItem"), owner: instance, topLevelObjects: &(instance!.topLevelObjects))
        instance?.load_Manual()
    }
    
    func load_Manual() {
        
        /// Setup statusbar item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.autosaveName = "MMFMenuBarItem" /// Probably unnecessary
        statusItem?.button?.title = ""
        let image = NSImage(named: "CoolMenuBarIcon")
        statusItem?.button?.image = image
        statusItem?.menu = menu
        //statusItem?.isVisible = false /// This makes the item forget its position when restarting the computer

        /// Turn off menuItem autoenabling
        ///     So we can control enabling through SwitchMaster
        statusItem?.menu?.autoenablesItems = false
        statusItem?.menu?.delegate = self
        
        /// Setup group menu item
        /// `.indentationLevel` doesn't work. Do indentation in IB autolayout instead
        appCompatItem.view = appCompatView
        
        /// Turn off group item
        //menu.removeItem(appCompatItem)

        /// Setup hint menu item
        appCompatHintItem.view = appCompatHintView
        
        /// Turn off hint
        menu.removeItem(appCompatHintItem)
        
        /// Load state
        MenuBarItem.reload()
    }
    
    // MARK: SwitchMaster interface
    
    static func enableButtonsItem(_ enable: Bool) { /// Note: [Mar 2025] 'enabled' doesn't mean the item is checked. It means that it's clickable and not grayed-out.
        assertRunLoop(CFRunLoopGetMain())
        instance?.buttonsEnabledItem.isEnabled = enable

    }
    static func enableScrollItem(_ enable: Bool) {
        assertRunLoop(CFRunLoopGetMain())
        instance?.scrollEnabledItem.isEnabled = enable
    }
    
    static func buttonsItemIsEnabled() -> Bool { /// This is for introspection for debugging SwitchMaster
        assertRunLoop(CFRunLoopGetMain())
        return instance?.buttonsEnabledItem.isEnabled ?? false
    }
    static func scrollItemIsEnabled() -> Bool {
        assertRunLoop(CFRunLoopGetMain())
        return instance?.scrollEnabledItem.isEnabled ?? false
    }
    
    // MARK: Reload
    
    @objc static func reload() {

        assertRunLoop(IOThread.runLoop())

        let shouldShow = config("General.showMenuBarItem") as? Bool ?? false
        mfrun(CFRunLoopGetMain()) {
            instance?.statusItem?.isVisible = shouldShow
        }

        let buttonsKilled = config("General.buttonKillSwitch") as? Bool ?? false
        let scrollKilled = config("General.scrollKillSwitch") as? Bool ?? false
        
        if shouldShow {

            mfrun(CFRunLoopGetMain()) {
                instance?.buttonsEnabledItem.state = !buttonsKilled ? .on : .off
                instance?.scrollEnabledItem.state = !scrollKilled ? .on : .off
            }
            
        }
        else {

            /// Disable all settings from the menuItem, if the menuItem is disabled
            /// Need to do the killed check to prevent infinite loops. (Not sure if true anymore). This would be easier if we just used the reactive ConfigValue instead.
            
            if (buttonsKilled || scrollKilled) {
                setConfig("General.scrollKillSwitch", false as NSObject)
                setConfig("General.buttonKillSwitch", false as NSObject)
                commitConfig()
            }
        }
    }
    
    // MARK: IBActions
    
    @IBAction func openMMF(_ sender: Any) {
        assertRunLoop(CFRunLoopGetMain())
        HelperUtility.openMainApp()
    }
    
    @IBAction func disableScroll(_ sender: NSMenuItem) {
        assertRunLoop(CFRunLoopGetMain())
        // TODO: Fix bug where scrolling freezes after turning smooth scroll back on
        
        /// Toggle
        sender.state = sender.state == .on ? .off : .on
        /// Set to config
        let killed = sender.state != .on
        mfrun(IOThread.runLoop()) {
            setConfig("General.scrollKillSwitch", killed as NSObject)
            commitConfig()
        }
    }
    
    @IBAction func disableButtons(_ sender: NSMenuItem) {
        assertRunLoop(CFRunLoopGetMain())
        /// Toggle
        sender.state = sender.state == .on ? .off : .on
        /// Set to config
        let killed = sender.state != .on
        mfrun(IOThread.runLoop()) {
            setConfig("General.buttonKillSwitch", killed as NSObject)
            commitConfig()
        }
    }
    
    @IBAction func checkUpdates(_ sender: Any) {
        
        /// Implement?
    }
    
    // MARK: - Per-App Quick Toggles (NSMenuDelegate)
    
    func menuNeedsUpdate(_ menu: NSMenu) {
        assertRunLoop(CFRunLoopGetMain())
        guard menu === self.menu else { return }
        updateCurrentAppSection()
    }
    
    private func updateCurrentAppSection() {
        let snap = AppPolicyManager.shared.currentMenuBarSnapshot()
        let showSection = (snap.identity != nil && !snap.isSelfApp && snap.identity?.canonicalPath != nil)
        
        if !showSection {
            removeCurrentAppSectionItems()
            return
        }
        
        if currentAppHeaderItem == nil {
            let sep = NSMenuItem.separator()
            let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            header.isEnabled = false
            
            let btnItem = NSMenuItem(
                title: MFLocalizedString("menubar.current-app.buttons", comment: "Menu bar item toggle for Buttons in current frontmost app"),
                action: #selector(toggleCurrentAppButtons(_:)),
                keyEquivalent: ""
            )
            btnItem.target = self
            btnItem.indentationLevel = 1
            if #available(macOS 11.0, *) {
                btnItem.image = NSImage(systemSymbolName: "rectangle", accessibilityDescription: nil)
            }
            
            let scrItem = NSMenuItem(
                title: MFLocalizedString("menubar.current-app.scrolling", comment: "Menu bar item toggle for Scrolling in current frontmost app"),
                action: #selector(toggleCurrentAppScroll(_:)),
                keyEquivalent: ""
            )
            scrItem.target = self
            scrItem.indentationLevel = 1
            if #available(macOS 11.0, *) {
                scrItem.image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: nil)
            }
            
            let insertIndex = max(0, menu.items.count - 2)
            menu.insertItem(sep, at: insertIndex)
            menu.insertItem(header, at: insertIndex + 1)
            menu.insertItem(btnItem, at: insertIndex + 2)
            menu.insertItem(scrItem, at: insertIndex + 3)
            
            currentAppSeparator = sep
            currentAppHeaderItem = header
            currentAppButtonsItem = btnItem
            currentAppScrollItem = scrItem
        }
        
        currentAppHeaderItem?.title = snap.displayName ?? ""
        currentAppHeaderItem?.image = snap.icon
        currentAppButtonsItem?.state = snap.buttonsEnabled ? .on : .off
        currentAppScrollItem?.state = snap.scrollEnabled ? .on : .off
    }
    
    private func removeCurrentAppSectionItems() {
        for item in [currentAppSeparator, currentAppHeaderItem, currentAppButtonsItem, currentAppScrollItem] {
            if let item, menu.items.contains(item) {
                menu.removeItem(item)
            }
        }
        currentAppSeparator = nil
        currentAppHeaderItem = nil
        currentAppButtonsItem = nil
        currentAppScrollItem = nil
    }
    
    @objc private func toggleCurrentAppButtons(_ sender: NSMenuItem) {
        assertRunLoop(CFRunLoopGetMain())
        let targetEnabled = (sender.state != .on)
        sender.state = targetEnabled ? .on : .off
        AppPolicyManager.shared.toggleDomainForCurrentFrontmostApp(domain: .buttons, targetEnabled: targetEnabled)
    }
    
    @objc private func toggleCurrentAppScroll(_ sender: NSMenuItem) {
        assertRunLoop(CFRunLoopGetMain())
        let targetEnabled = (sender.state != .on)
        sender.state = targetEnabled ? .on : .off
        AppPolicyManager.shared.toggleDomainForCurrentFrontmostApp(domain: .scrolling, targetEnabled: targetEnabled)
    }
    
}
