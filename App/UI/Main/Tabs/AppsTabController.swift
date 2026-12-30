//
// --------------------------------------------------------------------------
// AppsTabController.swift
// Created for Mac Mouse Fix (https://github.com/noah-nuebling/mac-mouse-fix)
// Licensed under the MMF License (https://github.com/noah-nuebling/mac-mouse-fix/blob/master/License)
// --------------------------------------------------------------------------
//

import Cocoa
import ReactiveSwift
import ReactiveCocoa

private final class AppsPolicyTableView: NSTableView {
    var onDeleteSelectedRow: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Backspace (51) or Forward Delete (117)
        if event.keyCode == 51 || event.keyCode == 117 {
            if selectedRow >= 0 {
                onDeleteSelectedRow?()
                return
            }
        }
        super.keyDown(with: event)
    }
}

private final class AppPolicyRowButton: NSButton {
    var rowIndex: Int = -1
    var domain: AppPolicyDomain = .buttons
}

final class AppsTabController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {

    private enum ColumnID {
        static let app = NSUserInterfaceItemIdentifier("application")
        static let buttons = NSUserInterfaceItemIdentifier("buttons")
        static let scrolling = NSUserInterfaceItemIdentifier("scrolling")
    }

    private static let tabWidth: CGFloat = 470
    private static let tabHeight: CGFloat = 420
    private static let toggleColumnWidth: CGFloat = 78

    // State
    private var policies: AppPoliciesConfig = .empty
    private var isWritingConfig = false

    // Views
    private var wrapperView: NSView!
    private var buttonsModeSegment: NSSegmentedControl!
    private var buttonsModeHint: NSTextField!
    private var scrollModeSegment: NSSegmentedControl!
    private var scrollModeHint: NSTextField!

    private var tableView: AppsPolicyTableView!
    private var scrollView: NSScrollView!
    private var emptyOverlay: NSView!
    private var addButton: NSButton!
    private var removeButton: NSButton!
    private var countLabel: NSTextField!

    private lazy var addMenu: NSMenu = {
        let menu = NSMenu(title: "")
        let runningItem = NSMenuItem(
            title: MFLocalizedString("apps-tab.add.running", comment: "Menu item for adding a running application"),
            action: nil,
            keyEquivalent: ""
        )
        runningItem.submenu = runningAppsSubmenu
        menu.addItem(runningItem)

        let finderItem = NSMenuItem(
            title: MFLocalizedString("apps-tab.add.finder", comment: "Menu item for choosing an application from Finder"),
            action: #selector(chooseFromFinderClicked(_:)),
            keyEquivalent: ""
        )
        finderItem.target = self
        menu.addItem(finderItem)
        return menu
    }()

    private lazy var runningAppsSubmenu: NSMenu = {
        let menu = NSMenu(title: "")
        menu.delegate = self
        return menu
    }()

    private lazy var rowContextMenu: NSMenu = {
        let menu = NSMenu(title: "")
        menu.delegate = self
        return menu
    }()

    // MARK: - View Lifecycle

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.tabWidth, height: Self.tabHeight))
        root.translatesAutoresizingMaskIntoConstraints = false

        // TabViewController.swift accesses view.subviews[0] for resizing & fade animations.
        let wrapper = NSView(frame: root.bounds)
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(wrapper)

        NSLayoutConstraint.activate([
            wrapper.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            wrapper.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            wrapper.topAnchor.constraint(equalTo: root.topAnchor),
            wrapper.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            wrapper.widthAnchor.constraint(equalToConstant: Self.tabWidth),
            wrapper.heightAnchor.constraint(equalToConstant: Self.tabHeight),
        ])

        self.wrapperView = wrapper
        self.view = root
        buildUI(in: wrapper)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        ReactiveConfig.shared.producer
            .take(during: reactive.lifetime)
            .observe(on: UIScheduler())
            .startWithValues { [weak self] newConfig in
                guard let self, !self.isWritingConfig else { return }
                let raw = newConfig.object(forCoolKeyPath: kMFConfigKeyAppPolicies) as? NSDictionary
                self.policies = AppPoliciesConfig.from(plistDict: raw)
                self.syncUIFromPolicies()
            }
    }

    // MARK: - UI Construction

    private func buildUI(in container: NSView) {
        let modeCard = makeModeCard()
        let tableCard = makeTableCard()
        let footer = makeFooterBar()

        modeCard.translatesAutoresizingMaskIntoConstraints = false
        tableCard.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(modeCard)
        container.addSubview(tableCard)
        container.addSubview(footer)

        NSLayoutConstraint.activate([
            modeCard.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            modeCard.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            modeCard.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),

            tableCard.topAnchor.constraint(equalTo: modeCard.bottomAnchor, constant: 14),
            tableCard.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            tableCard.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            tableCard.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),

            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
            footer.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    private func makeModeCard() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = NSSize(width: 14, height: 11)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Buttons row
        let (buttonsRow, bSeg, bHint) = makeDomainModeRow(
            symbolName: "rectangle",
            title: MFLocalizedString("apps-tab.column.buttons", comment: "Domain label: Buttons"),
            action: #selector(buttonsListModeChanged(_:))
        )
        self.buttonsModeSegment = bSeg
        self.buttonsModeHint = bHint

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        // Scrolling row
        let (scrollRow, sSeg, sHint) = makeDomainModeRow(
            symbolName: "arrow.up.and.down",
            title: MFLocalizedString("apps-tab.column.scrolling", comment: "Domain label: Scrolling"),
            action: #selector(scrollListModeChanged(_:))
        )
        self.scrollModeSegment = sSeg
        self.scrollModeHint = sHint

        stack.addArrangedSubview(buttonsRow)
        stack.addArrangedSubview(divider)
        stack.addArrangedSubview(scrollRow)

        let contentView = box.contentView!
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            buttonsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return box
    }

    private func makeDomainModeRow(
        symbolName: String,
        title: String,
        action: Selector
    ) -> (NSView, NSSegmentedControl, NSTextField) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 11.0, *) {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            iconView.contentTintColor = .secondaryLabelColor
        }
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let hintLabel = NSTextField(wrappingLabelWithString: "")
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 2
        hintLabel.lineBreakMode = .byWordWrapping

        let textStack = NSStackView(views: [titleLabel, hintLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let seg = NSSegmentedControl(
            labels: [
                MFLocalizedString("apps-tab.mode.blocklist", comment: "Blocklist mode segment title"),
                MFLocalizedString("apps-tab.mode.allowlist", comment: "Allowlist mode segment title"),
            ],
            trackingMode: .selectOne,
            target: self,
            action: action
        )
        seg.translatesAutoresizingMaskIntoConstraints = false
        seg.controlSize = .small
        seg.segmentDistribution = .fillEqually
        seg.setContentHuggingPriority(.required, for: .horizontal)
        seg.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(iconView)
        row.addSubview(textStack)
        row.addSubview(seg)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            textStack.topAnchor.constraint(equalTo: row.topAnchor),
            textStack.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: seg.leadingAnchor, constant: -10),

            seg.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            seg.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            seg.widthAnchor.constraint(greaterThanOrEqualToConstant: 146),
        ])

        return (row, seg, hintLabel)
    }

    private func makeTableCard() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = .zero

        // Header bar
        let headerBar = NSView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        let appHeader = NSTextField(labelWithString: MFLocalizedString("apps-tab.column.application", comment: "Apps table header: Application"))
        appHeader.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        appHeader.textColor = .secondaryLabelColor
        appHeader.translatesAutoresizingMaskIntoConstraints = false

        let btnHeader = NSTextField(labelWithString: MFLocalizedString("apps-tab.column.buttons", comment: "Apps table header: Buttons"))
        btnHeader.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        btnHeader.textColor = .secondaryLabelColor
        btnHeader.alignment = .center
        btnHeader.translatesAutoresizingMaskIntoConstraints = false

        let scrHeader = NSTextField(labelWithString: MFLocalizedString("apps-tab.column.scrolling", comment: "Apps table header: Scrolling"))
        scrHeader.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        scrHeader.textColor = .secondaryLabelColor
        scrHeader.alignment = .center
        scrHeader.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(appHeader)
        headerBar.addSubview(btnHeader)
        headerBar.addSubview(scrHeader)

        let headerDivider = NSBox()
        headerDivider.boxType = .separator
        headerDivider.translatesAutoresizingMaskIntoConstraints = false

        // Table
        let table = AppsPolicyTableView()
        table.headerView = nil
        table.rowHeight = 38
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .regular
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.menu = rowContextMenu
        table.onDeleteSelectedRow = { [weak self] in
            self?.removeSelectedApplication()
        }

        let appCol = NSTableColumn(identifier: ColumnID.app)
        appCol.resizingMask = .autoresizingMask
        appCol.minWidth = 140
        table.addTableColumn(appCol)

        let btnCol = NSTableColumn(identifier: ColumnID.buttons)
        btnCol.width = Self.toggleColumnWidth
        btnCol.minWidth = Self.toggleColumnWidth
        btnCol.maxWidth = Self.toggleColumnWidth
        btnCol.resizingMask = []
        table.addTableColumn(btnCol)

        let scrCol = NSTableColumn(identifier: ColumnID.scrolling)
        scrCol.width = Self.toggleColumnWidth
        scrCol.minWidth = Self.toggleColumnWidth
        scrCol.maxWidth = Self.toggleColumnWidth
        scrCol.resizingMask = []
        table.addTableColumn(scrCol)

        let sv = NSScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.drawsBackground = false
        sv.borderType = .noBorder
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.documentView = table

        // Empty state overlay
        let empty = NSView()
        empty.translatesAutoresizingMaskIntoConstraints = false
        let emptyLabel = NSTextField(wrappingLabelWithString: MFLocalizedString("apps-tab.empty.hint", comment: "Empty state hint in Apps tab"))
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = NSFont.systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        let emptyAddBtn = NSButton(
            title: MFLocalizedString("apps-tab.empty.add-button", comment: "Add Application button in empty state"),
            target: self,
            action: #selector(addButtonClicked(_:))
        )
        emptyAddBtn.translatesAutoresizingMaskIntoConstraints = false
        emptyAddBtn.bezelStyle = .rounded

        let emptyStack = NSStackView(views: [emptyLabel, emptyAddBtn])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 10
        emptyStack.translatesAutoresizingMaskIntoConstraints = false

        empty.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            emptyStack.centerXAnchor.constraint(equalTo: empty.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: empty.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
        ])

        let contentView = box.contentView!
        contentView.addSubview(headerBar)
        contentView.addSubview(headerDivider)
        contentView.addSubview(sv)
        contentView.addSubview(empty)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: contentView.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 26),

            appHeader.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 12),
            appHeader.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            scrHeader.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            scrHeader.widthAnchor.constraint(equalToConstant: Self.toggleColumnWidth),
            scrHeader.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            btnHeader.trailingAnchor.constraint(equalTo: scrHeader.leadingAnchor),
            btnHeader.widthAnchor.constraint(equalToConstant: Self.toggleColumnWidth),
            btnHeader.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            sv.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            sv.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sv.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            sv.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            empty.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            empty.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])

        self.tableView = table
        self.scrollView = sv
        self.emptyOverlay = empty
        return box
    }

    private func makeFooterBar() -> NSView {
        let bar = NSView()

        let add = NSButton(image: NSImage(named: NSImage.addTemplateName) ?? NSImage(), target: self, action: #selector(addButtonClicked(_:)))
        add.translatesAutoresizingMaskIntoConstraints = false
        add.bezelStyle = .smallSquare
        add.setAccessibilityLabel(MFLocalizedString("apps-tab.add.accessibility", comment: "Add application"))

        let remove = NSButton(image: NSImage(named: NSImage.removeTemplateName) ?? NSImage(), target: self, action: #selector(removeButtonClicked(_:)))
        remove.translatesAutoresizingMaskIntoConstraints = false
        remove.bezelStyle = .smallSquare
        remove.isEnabled = false
        remove.setAccessibilityLabel(MFLocalizedString("apps-tab.remove.accessibility", comment: "Remove application"))

        let count = NSTextField(labelWithString: "")
        count.translatesAutoresizingMaskIntoConstraints = false
        count.font = NSFont.systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor
        count.alignment = .right

        bar.addSubview(add)
        bar.addSubview(remove)
        bar.addSubview(count)

        NSLayoutConstraint.activate([
            add.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            add.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 26),
            add.heightAnchor.constraint(equalToConstant: 22),

            remove.leadingAnchor.constraint(equalTo: add.trailingAnchor, constant: 4),
            remove.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            remove.widthAnchor.constraint(equalToConstant: 26),
            remove.heightAnchor.constraint(equalToConstant: 22),

            count.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            count.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            count.leadingAnchor.constraint(greaterThanOrEqualTo: remove.trailingAnchor, constant: 8),
        ])

        self.addButton = add
        self.removeButton = remove
        self.countLabel = count
        return bar
    }

    // MARK: - Sync & Persist

    private func syncUIFromPolicies() {
        buttonsModeSegment.selectedSegment = (policies.buttonListMode == .allowlist) ? 1 : 0
        scrollModeSegment.selectedSegment = (policies.scrollListMode == .allowlist) ? 1 : 0

        buttonsModeHint.stringValue = (policies.buttonListMode == .allowlist)
            ? MFLocalizedString("apps-tab.hint.allowlist", comment: "Hint when Allowlist mode is active")
            : MFLocalizedString("apps-tab.hint.blocklist", comment: "Hint when Blocklist mode is active")

        let scrollHintSuffix = MFLocalizedString("apps-tab.hint.reverse-global", comment: "Note that Reverse Direction stays global")
        let baseScrollHint = (policies.scrollListMode == .allowlist)
            ? MFLocalizedString("apps-tab.hint.allowlist", comment: "Hint when Allowlist mode is active")
            : MFLocalizedString("apps-tab.hint.blocklist", comment: "Hint when Blocklist mode is active")
        scrollModeHint.stringValue = "\(baseScrollHint) · \(scrollHintSuffix)"

        let prevSelected = tableView.selectedRow
        tableView.reloadData()
        if prevSelected >= 0 && prevSelected < policies.applications.count {
            tableView.selectRowIndexes(IndexSet(integer: prevSelected), byExtendingSelection: false)
        }

        let isEmpty = policies.applications.isEmpty
        emptyOverlay.isHidden = !isEmpty
        removeButton.isEnabled = (tableView.selectedRow >= 0 && !isEmpty)

        if isEmpty {
            countLabel.stringValue = ""
        } else {
            let fmt = MFLocalizedString("apps-tab.count-format", comment: "Footer count format, e.g. %d apps")
            countLabel.stringValue = String(format: fmt, policies.applications.count)
        }
    }

    private func savePolicies(_ updated: AppPoliciesConfig) {
        self.policies = updated
        isWritingConfig = true
        setConfig(kMFConfigKeyAppPolicies, updated.toPlistDict())
        commitConfig()
        isWritingConfig = false
        syncUIFromPolicies()
    }

    // MARK: - Actions

    @objc private func buttonsListModeChanged(_ sender: NSSegmentedControl) {
        var updated = policies
        updated.buttonListMode = (sender.selectedSegment == 1) ? .allowlist : .blocklist
        savePolicies(updated)
    }

    @objc private func scrollListModeChanged(_ sender: NSSegmentedControl) {
        var updated = policies
        updated.scrollListMode = (sender.selectedSegment == 1) ? .allowlist : .blocklist
        savePolicies(updated)
    }

    @objc private func addButtonClicked(_ sender: NSButton) {
        let anchor = (sender === addButton) ? addButton! : sender
        addMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    @objc private func removeButtonClicked(_ sender: NSButton) {
        removeSelectedApplication()
    }

    private func removeSelectedApplication() {
        let row = tableView.selectedRow
        removeApplication(at: row)
    }

    private func removeApplication(at index: Int) {
        guard index >= 0, index < policies.applications.count else { return }
        var updated = policies
        updated.applications.remove(at: index)
        savePolicies(updated)
    }

    @objc private func rowToggleClicked(_ sender: AppPolicyRowButton) {
        let row = sender.rowIndex
        guard row >= 0, row < policies.applications.count else { return }
        let targetEnabled = (sender.state == .on)
        var updated = policies
        let listMode = (sender.domain == .buttons) ? updated.buttonListMode : updated.scrollListMode
        let mode = CompiledAppPolicy.modeForToggle(enabled: targetEnabled, listMode: listMode)
        switch sender.domain {
        case .buttons: updated.applications[row].buttonMode = mode
        case .scrolling: updated.applications[row].scrollMode = mode
        }
        savePolicies(updated)
    }

    @objc private func chooseFromFinderClicked(_ sender: Any?) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url,
                  let identity = AppIdentity.from(fileURL: url) else { return }
            self?.addApplication(identity: identity)
        }
    }

    @objc private func runningAppMenuItemClicked(_ sender: NSMenuItem) {
        guard let runningApp = sender.representedObject as? NSRunningApplication,
              let identity = AppIdentity(runningApplication: runningApp) else { return }
        addApplication(identity: identity)
    }

    private func addApplication(identity: AppIdentity) {
        guard let canonicalPath = identity.canonicalPath else { return }
        if let existingIdx = policies.findIndex(for: identity) {
            tableView.selectRowIndexes(IndexSet(integer: existingIdx), byExtendingSelection: false)
            tableView.scrollRowToVisible(existingIdx)
            return
        }
        // In Blocklist mode, adding an app defaults both domains to `.disabled`?
        // No! Keep both orthogonal: default to `.inherit` so the user explicitly picks
        // which domain(s) to disable (in Blocklist) or enable (in Allowlist), preventing
        // unintended cross-domain side effects.
        let entry = AppPolicyEntry(
            path: canonicalPath,
            bundleIdentifier: identity.bundleIdentifier,
            displayName: identity.displayName,
            scrollMode: .inherit,
            buttonMode: .inherit
        )
        var updated = policies
        updated.applications.append(entry)
        savePolicies(updated)

        let newRow = updated.applications.count - 1
        if newRow >= 0 {
            tableView.selectRowIndexes(IndexSet(integer: newRow), byExtendingSelection: false)
            tableView.scrollRowToVisible(newRow)
            removeButton.isEnabled = true
        }
    }

    @objc private func revealInFinderMenuItemClicked(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func removeContextMenuItemClicked(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? Int else { return }
        removeApplication(at: row)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === runningAppsSubmenu {
            menu.removeAllItems()
            let apps = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != kMFBundleIDApp }
                .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }

            for app in apps {
                guard let identity = AppIdentity(runningApplication: app),
                      let path = identity.canonicalPath else { continue }
                let title = identity.displayName ?? (path as NSString).lastPathComponent
                let item = NSMenuItem(title: title, action: #selector(runningAppMenuItemClicked(_:)), keyEquivalent: "")
                item.representedObject = app
                let icon = NSWorkspace.shared.icon(forFile: path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon

                let alreadyAdded = policies.findIndex(for: identity) != nil
                if alreadyAdded {
                    item.state = .on
                    item.isEnabled = false
                    item.target = nil
                } else {
                    item.target = self
                }
                menu.addItem(item)
            }
            if menu.items.isEmpty {
                let empty = NSMenuItem(title: MFLocalizedString("apps-tab.add.none", comment: "No running apps"), action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            }
        } else if menu === rowContextMenu {
            menu.removeAllItems()
            let row = tableView.clickedRow
            guard row >= 0, row < policies.applications.count else { return }
            let entry = policies.applications[row]

            let revealItem = NSMenuItem(
                title: MFLocalizedString("apps-tab.context.reveal", comment: "Reveal in Finder"),
                action: #selector(revealInFinderMenuItemClicked(_:)),
                keyEquivalent: ""
            )
            revealItem.target = self
            revealItem.representedObject = entry.path
            menu.addItem(revealItem)

            menu.addItem(.separator())

            let removeItem = NSMenuItem(
                title: MFLocalizedString("apps-tab.context.remove", comment: "Remove app entry"),
                action: #selector(removeContextMenuItemClicked(_:)),
                keyEquivalent: ""
            )
            removeItem.target = self
            removeItem.representedObject = row
            menu.addItem(removeItem)
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        return policies.applications.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let colID = tableColumn?.identifier,
              row >= 0, row < policies.applications.count else { return nil }
        let entry = policies.applications[row]

        switch colID {
        case ColumnID.app:
            let cell = (tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView) ?? makeAppCell(identifier: colID)
            let icon = NSWorkspace.shared.icon(forFile: entry.path)
            icon.size = NSSize(width: 22, height: 22)
            cell.imageView?.image = icon
            cell.textField?.stringValue = entry.resolvedDisplayName()
            cell.toolTip = entry.bundleIdentifier.map { "\($0)\n\(entry.path)" } ?? entry.path
            return cell

        case ColumnID.buttons:
            let cell = (tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView) ?? makeToggleCell(identifier: colID, domain: .buttons)
            if let btn = cell.subviews.first as? AppPolicyRowButton {
                btn.rowIndex = row
                btn.domain = .buttons
                let enabled = CompiledAppPolicy.evaluate(listMode: policies.buttonListMode, entryMode: entry.buttonMode)
                btn.state = enabled ? .on : .off
                btn.toolTip = entry.buttonMode.rawValue
            }
            return cell

        case ColumnID.scrolling:
            let cell = (tableView.makeView(withIdentifier: colID, owner: self) as? NSTableCellView) ?? makeToggleCell(identifier: colID, domain: .scrolling)
            if let btn = cell.subviews.first as? AppPolicyRowButton {
                btn.rowIndex = row
                btn.domain = .scrolling
                let enabled = CompiledAppPolicy.evaluate(listMode: policies.scrollListMode, entryMode: entry.scrollMode)
                btn.state = enabled ? .on : .off
                btn.toolTip = entry.scrollMode.rawValue
            }
            return cell

        default:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = (tableView.selectedRow >= 0 && !policies.applications.isEmpty)
    }

    private func makeAppCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier

        let iv = NSImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.imageScaling = .scaleProportionallyUpOrDown

        let tf = NSTextField(labelWithString: "")
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.font = NSFont.systemFont(ofSize: 13)
        tf.textColor = .labelColor
        tf.lineBreakMode = .byTruncatingTail

        cell.addSubview(iv)
        cell.addSubview(tf)
        cell.imageView = iv
        cell.textField = tf

        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 22),
            iv.heightAnchor.constraint(equalToConstant: 22),

            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 8),
            tf.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeToggleCell(identifier: NSUserInterfaceItemIdentifier, domain: AppPolicyDomain) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier

        let checkbox = AppPolicyRowButton(checkboxWithTitle: "", target: self, action: #selector(rowToggleClicked(_:)))
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        checkbox.domain = domain
        cell.addSubview(checkbox)

        NSLayoutConstraint.activate([
            checkbox.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            checkbox.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
