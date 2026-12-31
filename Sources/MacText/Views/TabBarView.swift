import AppKit

extension NSPasteboard.PasteboardType {
    static let macTextTab = NSPasteboard.PasteboardType("com.mactext.tab")
}

final class TabBarView: NSView, NSDraggingSource {
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onToggleSidebar: (() -> Void)?
    var onNewFile: (() -> Void)?
    var onRename: ((UUID) -> Void)?
    var onCloseOthers: ((UUID) -> Void)?
    var onDetach: ((UUID, NSPoint) -> Void)?
    var onReorder: ((UUID, Int) -> Void)?
    var onAcceptDrop: ((UUID, Int?) -> Bool)?
    /// Merge tab into another existing window (restore after tear-off).
    var onMergeInto: ((UUID, MainWindowController) -> Void)?
    weak var windowOwner: MainWindowController?

    private let sidebarButton = NSButton(frame: .zero)
    private let newFileButton = NSButton(frame: .zero)
    private let scrollLeftButton = NSButton(frame: .zero)
    private let scrollRightButton = NSButton(frame: .zero)
    private let tabClipView = TabClipView(frame: .zero)
    private var tabEndX: CGFloat = 44
    private var selectedID: UUID?
    private var documents: [TextDocument] = []
    private var dragDocumentID: UUID?
    private var dragStartPoint: NSPoint = .zero
    private var didDrag = false
    private var dropIndex: Int?
    /// True after `beginDraggingSession` until the session ends.
    private(set) var isTabDraggingSessionActive = false

    private let leadingChrome: CGFloat = 44
    private let trailingChromeBase: CGFloat = 34
    private let overflowArrowWidth: CGFloat = 40
    private let preferredTabWidth: CGFloat = 148
    private let minTabWidth: CGFloat = 118
    private var tabWidth: CGFloat = 148
    private var tabScrollOffset: CGFloat = 0
    private var showsOverflowArrows = false
    private var trailingChrome: CGFloat { trailingChromeBase + (showsOverflowArrows ? overflowArrowWidth : 0) }
    private var theme = EditorTheme.ink
    private var sidebarVisible = true
    private var isReloading = false
    private var isPanning = false
    private var isReordering = false
    private var panStartX: CGFloat = 0
    private var panStartOffset: CGFloat = 0
    private var lastAutoScrollSelectedID: UUID?
    private var dragStartTime: TimeInterval = 0
    private var reorderArmed = false
    private var dragMovedEarly = false
    private let reorderHold: TimeInterval = 0.18
    private var userPannedTabs = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        tabClipView.clipsToBounds = true
        tabClipView.owner = self
        addSubview(tabClipView)
        registerForDraggedTypes([.macTextTab, .string])
        configureChromeButtons()
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isOpaque: Bool { true }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureChromeButtons() {
        for button in [sidebarButton, newFileButton, scrollLeftButton, scrollRightButton] {
            button.bezelStyle = .inline
            button.isBordered = false
            button.imagePosition = .imageOnly
            addSubview(button)
        }
        scrollLeftButton.target = self
        scrollLeftButton.action = #selector(scrollTabsLeft)
        scrollLeftButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Scroll tabs left")
        scrollLeftButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        scrollLeftButton.isHidden = true

        scrollRightButton.target = self
        scrollRightButton.action = #selector(scrollTabsRight)
        scrollRightButton.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Scroll tabs right")
        scrollRightButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        scrollRightButton.isHidden = true
        sidebarButton.target = self
        sidebarButton.action = #selector(toggleSidebar)
        sidebarButton.toolTip = L10n.toggleSidebar + " (⌘B)"

        newFileButton.target = self
        newFileButton.action = #selector(newFile)
        newFileButton.toolTip = L10n.newFile + " (⌘N)"
        newFileButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L10n.newFile)
        newFileButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            if let doc = documentAt(x: local.x),
               !isPointOnCloseButton(local, documentID: doc.id) {
                onSelect?(doc.id)
                // Show the rename sheet after this click finishes so tab drag tracking can end.
                DispatchQueue.main.async { [weak self] in
                    self?.onRename?(doc.id)
                }
                return
            }
            if local.x >= tabEndX && local.x < newFileButton.frame.minX - 4 {
                onNewFile?()
                return
            }
        }
        if let doc = documentAt(x: local.x),
           !isPointOnCloseButton(local, documentID: doc.id) {
            dragDocumentID = doc.id
            dragStartPoint = local
            dragStartTime = event.timestamp
            didDrag = false
            isReordering = false
            isPanning = false
            // Overflow: drag pans immediately; hold briefly, then drag to reorder.
            reorderArmed = maxTabScroll() <= 0.5
            dragMovedEarly = false
            return
        }
        if local.x >= leadingChrome, local.x < bounds.width - trailingChrome, maxTabScroll() > 0.5 {
            isPanning = true
            panStartX = local.x
            panStartOffset = tabScrollOffset
            userPannedTabs = true
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)

        if isPanning {
            tabScrollOffset = min(max(0, panStartOffset - (local.x - panStartX)), maxTabScroll())
            layoutTabs()
            return
        }

        guard let id = dragDocumentID else {
            super.mouseDragged(with: event)
            return
        }
        let dx = local.x - dragStartPoint.x
        let dy = local.y - dragStartPoint.y
        let distance = hypot(dx, dy)
        guard distance > 4 else { return }
        didDrag = true

        let leftBar = local.y < -10 || local.y > bounds.height + 10
            || local.x < -8 || local.x > bounds.width + 8
        if leftBar || (abs(dy) > 18 && abs(dy) > abs(dx)) {
            beginTearOffDrag(id: id, event: event, local: local)
            return
        }

        if !reorderArmed {
            if event.timestamp - dragStartTime < reorderHold {
                dragMovedEarly = true
            }
            if dragMovedEarly {
                isPanning = true
                panStartX = dragStartPoint.x
                panStartOffset = tabScrollOffset
                userPannedTabs = true
                tabScrollOffset = min(max(0, panStartOffset - (local.x - panStartX)), maxTabScroll())
                layoutTabs()
                return
            }
            reorderArmed = true
        }

        isReordering = true
        autoScrollTabsIfNeeded(at: local.x)
        dropIndex = dropIndexAt(x: local.x)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            isPanning = false
            snapTabScroll()
            layoutTabs()
            dragDocumentID = nil
            didDrag = false
            reorderArmed = false
            return
        }
        if isReordering, let id = dragDocumentID, let dropIndex {
            isReordering = false
            self.dropIndex = nil
            dragDocumentID = nil
            didDrag = false
            reorderArmed = false
            onSelect?(id)
            onReorder?(id, dropIndex)
            needsDisplay = true
            return
        }
        if let id = dragDocumentID, !didDrag {
            onSelect?(id)
        }
        dragDocumentID = nil
        didDrag = false
        isReordering = false
        reorderArmed = false
        dropIndex = nil
        super.mouseUp(with: event)
    }

    private func beginTearOffDrag(id: UUID, event: NSEvent, local: NSPoint) {
        isReordering = false
        dropIndex = nil
        let pb = NSPasteboardItem()
        pb.setString(id.uuidString, forType: .macTextTab)
        pb.setString(id.uuidString, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: pb)
        let tabRect = tabFrame(for: id) ?? NSRect(x: local.x - 60, y: 0, width: tabWidth, height: 32)
        item.setDraggingFrame(tabRect, contents: snapshotTab(id: id))

        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        isTabDraggingSessionActive = true
        dragDocumentID = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()

        let newItem = NSMenuItem(title: L10n.newFile, action: #selector(newFile), keyEquivalent: "n")
        newItem.keyEquivalentModifierMask = .command
        newItem.target = self
        menu.addItem(newItem)
        menu.addItem(NSMenuItem.separator())

        if let doc = documentAt(x: local.x) {
            let rename = NSMenuItem(title: L10n.rename, action: #selector(contextRename(_:)), keyEquivalent: "")
            rename.target = self
            rename.representedObject = doc.id
            menu.addItem(rename)

            if let index = documents.firstIndex(where: { $0.id == doc.id }) {
                if index > 0 {
                    let left = NSMenuItem(title: L10n.moveTabLeft, action: #selector(contextMoveLeft(_:)), keyEquivalent: "")
                    left.target = self
                    left.representedObject = doc.id
                    menu.addItem(left)
                }
                if index < documents.count - 1 {
                    let right = NSMenuItem(title: L10n.moveTabRight, action: #selector(contextMoveRight(_:)), keyEquivalent: "")
                    right.target = self
                    right.representedObject = doc.id
                    menu.addItem(right)
                }
            }

            let close = NSMenuItem(title: L10n.close, action: #selector(contextClose(_:)), keyEquivalent: "w")
            close.keyEquivalentModifierMask = .command
            close.target = self
            close.representedObject = doc.id
            menu.addItem(close)

            let closeOthers = NSMenuItem(title: L10n.closeOthers, action: #selector(contextCloseOthers(_:)), keyEquivalent: "")
            closeOthers.target = self
            closeOthers.representedObject = doc.id
            menu.addItem(closeOthers)

            if documents.count > 1 {
                let moveNew = NSMenuItem(
                    title: L10n.moveTabToNewWindow,
                    action: #selector(contextMoveToNewWindow(_:)),
                    keyEquivalent: ""
                )
                moveNew.target = self
                moveNew.representedObject = doc.id
                menu.addItem(moveNew)
            }

            // Restore / merge into another MacText window.
            let others = WindowManager.shared.windows.filter { $0 !== windowOwner }
            if !others.isEmpty {
                if others.count == 1, let only = others.first {
                    let merge = NSMenuItem(
                        title: L10n.mergeTabIntoWindow,
                        action: #selector(contextMergeInto(_:)),
                        keyEquivalent: ""
                    )
                    merge.target = self
                    merge.representedObject = ["id": doc.id, "window": only] as [String: Any]
                    menu.addItem(merge)
                } else {
                    let parent = NSMenuItem(title: L10n.mergeTabIntoWindow, action: nil, keyEquivalent: "")
                    let sub = NSMenu(title: L10n.mergeTabIntoWindow)
                    for win in others {
                        let label = win.window?.title
                            ?? win.selectedDocument?.displayTitle
                            ?? "MacText"
                        let item = NSMenuItem(
                            title: String(format: L10n.mergeTabInto, label),
                            action: #selector(contextMergeInto(_:)),
                            keyEquivalent: ""
                        )
                        item.target = self
                        item.representedObject = ["id": doc.id, "window": win] as [String: Any]
                        sub.addItem(item)
                    }
                    parent.submenu = sub
                    menu.addItem(parent)
                }
            }
        } else {
            let closeCurrent = NSMenuItem(title: L10n.closeTab, action: #selector(closeCurrentTab), keyEquivalent: "w")
            closeCurrent.keyEquivalentModifierMask = .command
            closeCurrent.target = self
            menu.addItem(closeCurrent)
        }

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else {
            super.otherMouseDown(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        if let doc = documentAt(x: local.x) {
            onClose?(doc.id)
        }
    }

    // MARK: - Dragging source

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .move
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        defer {
            dropIndex = nil
            isTabDraggingSessionActive = false
            needsDisplay = true
        }
        guard let raw = session.draggingPasteboard.string(forType: .string)
                ?? session.draggingPasteboard.string(forType: .macTextTab),
              let id = UUID(uuidString: raw) else { return }

        // Successful drop onto a tab bar already handled reorder/merge.
        guard operation.isEmpty else { return }

        // Dropped on another MacText window body → merge into that window.
        if let target = WindowManager.shared.windows.first(where: {
            $0 !== windowOwner && ($0.window?.frame.contains(screenPoint) == true)
        }) {
            if let source = windowOwner ?? WindowManager.shared.window(containing: id) {
                WindowManager.shared.moveTab(id, from: source, to: target, at: nil)
            }
            return
        }

        // Dropped outside tab bars (desktop, or this window's editor) → tear off for side-by-side.
        onDetach?(id, screenPoint)
    }

    // MARK: - Dragging destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropIndex(sender)
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let local = convert(sender.draggingLocation, from: nil)
        autoScrollTabsIfNeeded(at: local.x)
        updateDropIndex(sender)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropIndex = nil
        needsDisplay = true
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let raw = sender.draggingPasteboard.string(forType: .string)
                ?? sender.draggingPasteboard.string(forType: .macTextTab),
              let id = UUID(uuidString: raw) else { return false }
        let index = dropIndex
        dropIndex = nil
        needsDisplay = true
        return onAcceptDrop?(id, index) ?? false
    }

    private func updateDropIndex(_ sender: NSDraggingInfo) {
        let local = convert(sender.draggingLocation, from: nil)
        dropIndex = dropIndexAt(x: local.x)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let dropIndex {
            let x = tabOriginX(for: dropIndex)
            NSColor.controlAccentColor.setFill()
            NSRect(x: x - 1, y: 2, width: 2, height: bounds.height - 4).fill()
        }
    }

    override func layout() {
        super.layout()
        guard !isReloading else { return }
        recomputeTabMetrics()
        if !isPanning, !isReordering, !userPannedTabs,
           selectedID != lastAutoScrollSelectedID || !isSelectedTabVisible() {
            scrollSelectedTabIntoView()
            lastAutoScrollSelectedID = selectedID
        } else if selectedID != lastAutoScrollSelectedID {
            lastAutoScrollSelectedID = selectedID
            userPannedTabs = false
        }
        layoutTabs()
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX
            : event.scrollingDeltaY
        guard maxTabScroll() > 0.5 else {
            super.scrollWheel(with: event)
            return
        }
        tabScrollOffset = min(max(0, tabScrollOffset - delta), maxTabScroll())
        userPannedTabs = true
        layoutTabs()
    }

    func updateTitles(documents: [TextDocument], selectedID: UUID?) {
        self.documents = documents
        self.selectedID = selectedID
        let tabButtons = tabClipView.subviews.compactMap { $0 as? NSButton }.filter { $0.action == #selector(selectTab(_:)) }
        guard tabButtons.count == documents.count else { return }
        for (idx, doc) in documents.enumerated() {
            tabButtons[idx].title = "  " + doc.displayTitle
        }
    }

    func reload(documents: [TextDocument], selectedID: UUID?, theme: EditorTheme, showSidebar: Bool) {
        isReloading = true
        defer { isReloading = false }

        self.documents = documents
        self.selectedID = selectedID
        self.theme = theme
        self.sidebarVisible = showSidebar

        let keep: Set<ObjectIdentifier> = [
            ObjectIdentifier(sidebarButton),
            ObjectIdentifier(newFileButton),
            ObjectIdentifier(scrollLeftButton),
            ObjectIdentifier(scrollRightButton),
            ObjectIdentifier(tabClipView)
        ]
        subviews.forEach { view in
            if !keep.contains(ObjectIdentifier(view)) {
                view.removeFromSuperview()
            }
        }
        if sidebarButton.superview == nil { addSubview(sidebarButton) }
        if newFileButton.superview == nil { addSubview(newFileButton) }
        if scrollLeftButton.superview == nil { addSubview(scrollLeftButton) }
        if scrollRightButton.superview == nil { addSubview(scrollRightButton) }
        if tabClipView.superview == nil { addSubview(tabClipView) }
        tabClipView.subviews.forEach { $0.removeFromSuperview() }

        wantsLayer = true
        clipsToBounds = true
        layer?.backgroundColor = theme.editorChrome.cgColor

        sidebarButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: L10n.toggleSidebar)
        sidebarButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        sidebarButton.contentTintColor = showSidebar ? theme.accent : theme.lineNumber
        sidebarButton.toolTip = (showSidebar ? L10n.hideSidebar : L10n.showSidebar) + " (⌘B)"

        let bottomRule = NSView(frame: .zero)
        bottomRule.identifier = NSUserInterfaceItemIdentifier("tab.bottomRule")
        bottomRule.wantsLayer = true
        bottomRule.layer?.backgroundColor = theme.divider.cgColor
        addSubview(bottomRule)

        let leadingDivider = NSView(frame: .zero)
        leadingDivider.identifier = NSUserInterfaceItemIdentifier("tab.leadingDivider")
        leadingDivider.wantsLayer = true
        leadingDivider.layer?.backgroundColor = theme.divider.cgColor
        addSubview(leadingDivider)

        for doc in documents {
            let selected = doc.id == selectedID

            let bg = NSView(frame: .zero)
            bg.identifier = NSUserInterfaceItemIdentifier("bg." + doc.id.uuidString)
            bg.wantsLayer = true
            bg.layer?.backgroundColor = (selected ? theme.tabActive : theme.tabInactive).cgColor
            tabClipView.addSubview(bg)

            let tab = TabChromeButton(frame: .zero)
            tab.title = "  " + doc.displayTitle
            tab.bezelStyle = .shadowlessSquare
            tab.isBordered = false
            tab.font = NSFont.systemFont(ofSize: 12, weight: selected ? .medium : .regular)
            tab.alignment = .left
            tab.lineBreakMode = .byTruncatingTail
            if let cell = tab.cell as? NSButtonCell {
                cell.lineBreakMode = .byTruncatingTail
                cell.truncatesLastVisibleLine = true
            }
            tab.contentTintColor = selected ? theme.foreground : theme.lineNumber
            tab.wantsLayer = true
            tab.layer?.backgroundColor = NSColor.clear.cgColor
            tab.target = self
            tab.action = #selector(selectTab(_:))
            tab.identifier = NSUserInterfaceItemIdentifier(doc.id.uuidString)
            tabClipView.addSubview(tab)

            let close = NSButton(frame: .zero)
            close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.close)
            close.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            close.imagePosition = .imageOnly
            close.isBordered = false
            close.bezelStyle = .inline
            close.contentTintColor = theme.lineNumber
            close.target = self
            close.action = #selector(closeTab(_:))
            close.identifier = NSUserInterfaceItemIdentifier("close." + doc.id.uuidString)
            tabClipView.addSubview(close)

            if selected {
                let accent = NSView(frame: .zero)
                accent.identifier = NSUserInterfaceItemIdentifier("accent." + doc.id.uuidString)
                accent.wantsLayer = true
                accent.layer?.backgroundColor = theme.accent.cgColor
                accent.layer?.cornerRadius = 1
                tabClipView.addSubview(accent)
            }

            let divider = NSView(frame: .zero)
            divider.identifier = NSUserInterfaceItemIdentifier("divider." + doc.id.uuidString)
            divider.wantsLayer = true
            divider.layer?.backgroundColor = theme.divider.cgColor
            tabClipView.addSubview(divider)
        }

        newFileButton.contentTintColor = theme.lineNumber
        scrollLeftButton.contentTintColor = theme.lineNumber
        scrollRightButton.contentTintColor = theme.lineNumber
        // Keep chrome above tabs so overflow arrows stay clickable.
        addSubview(sidebarButton)
        addSubview(scrollLeftButton)
        addSubview(scrollRightButton)
        addSubview(newFileButton)
        if !userPannedTabs {
            scrollSelectedTabIntoView()
        }
        lastAutoScrollSelectedID = selectedID
        layoutTabs()
    }

    private func layoutTabs() {
        recomputeTabMetrics()
        sidebarButton.frame = NSRect(x: 6, y: 4, width: 28, height: 24)

        if let bottomRule = subviews.first(where: { $0.identifier?.rawValue == "tab.bottomRule" }) {
            bottomRule.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        }
        if let leadingDivider = subviews.first(where: { $0.identifier?.rawValue == "tab.leadingDivider" }) {
            leadingDivider.frame = NSRect(x: 38, y: 8, width: 1, height: 16)
        }

        tabClipView.frame = NSRect(
            x: leadingChrome,
            y: 0,
            width: availableTabStripWidth(),
            height: bounds.height
        )

        let visibleMin = leadingChrome
        let visibleMax = max(leadingChrome, bounds.width - trailingChrome)

        for (index, doc) in documents.enumerated() {
            let frame = tabFrame(at: index)
            let clipFrame = NSRect(
                x: frame.minX - leadingChrome,
                y: frame.minY,
                width: frame.width,
                height: frame.height
            )
            let visible = frame.maxX > visibleMin + 2 && frame.minX < visibleMax - 2

            if let bg = tabClipView.subviews.first(where: { $0.identifier?.rawValue == "bg." + doc.id.uuidString }) {
                bg.frame = clipFrame
                bg.isHidden = !visible
            }
            if let tab = tabButton(for: doc.id) {
                // Leave room on the right so the title never covers the close button.
                tab.frame = NSRect(x: clipFrame.minX, y: clipFrame.minY, width: max(24, clipFrame.width - 20), height: clipFrame.height)
                tab.isHidden = !visible
            }
            if let close = closeButton(for: doc.id) {
                close.frame = NSRect(x: clipFrame.maxX - 20, y: 9, width: 14, height: 14)
                close.isHidden = !visible || frame.width < 52
            }
            if let accent = tabClipView.subviews.first(where: { $0.identifier?.rawValue == "accent." + doc.id.uuidString }) {
                accent.frame = NSRect(x: clipFrame.minX + 10, y: 0, width: max(0, clipFrame.width - 20), height: 2)
                accent.isHidden = !visible
            }
            if let divider = tabClipView.subviews.first(where: { $0.identifier?.rawValue == "divider." + doc.id.uuidString }) {
                divider.frame = NSRect(x: clipFrame.maxX - 1, y: 8, width: 1, height: 16)
                divider.isHidden = !visible
            }
        }

        tabEndX = tabOriginX(for: documents.count)
        let plusX = bounds.width - 28
        newFileButton.frame = NSRect(x: plusX, y: 5, width: 22, height: 22)

        scrollLeftButton.isHidden = !showsOverflowArrows
        scrollRightButton.isHidden = !showsOverflowArrows
        if showsOverflowArrows {
            scrollRightButton.frame = NSRect(x: plusX - 20, y: 6, width: 18, height: 20)
            scrollLeftButton.frame = NSRect(x: plusX - 40, y: 6, width: 18, height: 20)
            scrollLeftButton.isEnabled = tabScrollOffset > 0.5
            scrollRightButton.isEnabled = tabScrollOffset < maxTabScroll() - 0.5
            scrollLeftButton.alphaValue = scrollLeftButton.isEnabled ? 1 : 0.35
            scrollRightButton.alphaValue = scrollRightButton.isEnabled ? 1 : 0.35
        }
        needsDisplay = true
    }

    private func recomputeTabMetrics() {
        showsOverflowArrows = false
        applyTabWidthFit()
        if CGFloat(documents.count) * minTabWidth > availableTabStripWidth() + 0.5 {
            showsOverflowArrows = true
            applyTabWidthFit()
        }
        tabScrollOffset = min(max(0, tabScrollOffset), maxTabScroll())
    }

    private func applyTabWidthFit() {
        let available = max(minTabWidth, bounds.width - leadingChrome - trailingChrome)
        let count = max(documents.count, 1)
        let fitted = available / CGFloat(count)
        tabWidth = min(preferredTabWidth, max(minTabWidth, fitted))
    }

    private func snapTabScroll() {
        guard tabWidth > 0 else { return }
        tabScrollOffset = (tabScrollOffset / tabWidth).rounded() * tabWidth
        tabScrollOffset = min(max(0, tabScrollOffset), maxTabScroll())
    }

    private func autoScrollTabsIfNeeded(at x: CGFloat) {
        guard maxTabScroll() > 0.5 else { return }
        let edge: CGFloat = 28
        if x < leadingChrome + edge {
            tabScrollOffset = max(0, tabScrollOffset - tabWidth * 0.35)
            layoutTabs()
        } else if x > bounds.width - trailingChrome - edge {
            tabScrollOffset = min(maxTabScroll(), tabScrollOffset + tabWidth * 0.35)
            layoutTabs()
        }
    }

    private func isSelectedTabVisible() -> Bool {
        guard let selectedID,
              let index = documents.firstIndex(where: { $0.id == selectedID }) else { return true }
        let start = CGFloat(index) * tabWidth
        let end = start + tabWidth
        return start >= tabScrollOffset - 0.5 && end <= tabScrollOffset + availableTabStripWidth() + 0.5
    }

    @objc private func scrollTabsLeft() {
        tabScrollOffset = max(0, tabScrollOffset - tabWidth)
        snapTabScroll()
        userPannedTabs = true
        layoutTabs()
    }

    @objc private func scrollTabsRight() {
        tabScrollOffset = min(maxTabScroll(), tabScrollOffset + tabWidth)
        snapTabScroll()
        userPannedTabs = true
        layoutTabs()
    }

    private func availableTabStripWidth() -> CGFloat {
        max(0, bounds.width - leadingChrome - trailingChrome)
    }

    private func maxTabScroll() -> CGFloat {
        max(0, CGFloat(documents.count) * tabWidth - availableTabStripWidth())
    }

    private func tabOriginX(for index: Int) -> CGFloat {
        leadingChrome + CGFloat(index) * tabWidth - tabScrollOffset
    }

    private func tabFrame(at index: Int) -> NSRect {
        NSRect(x: tabOriginX(for: index), y: 1, width: tabWidth, height: 31)
    }

    private func scrollSelectedTabIntoView() {
        guard let selectedID,
              let index = documents.firstIndex(where: { $0.id == selectedID }) else { return }
        recomputeTabMetrics()
        let start = CGFloat(index) * tabWidth
        let end = start + tabWidth
        let visible = availableTabStripWidth()
        if start < tabScrollOffset {
            tabScrollOffset = start
        } else if end > tabScrollOffset + visible {
            tabScrollOffset = end - visible
        }
        tabScrollOffset = min(max(0, tabScrollOffset), maxTabScroll())
        snapTabScroll()
    }

    private func dropIndexAt(x: CGFloat) -> Int {
        if x < leadingChrome { return 0 }
        let raw = (x - leadingChrome + tabScrollOffset) / max(tabWidth, 1)
        return min(max(0, Int(raw.rounded())), documents.count)
    }

    private func documentAt(x: CGFloat) -> TextDocument? {
        guard x >= leadingChrome, x < bounds.width - trailingChrome else { return nil }
        let index = Int((x - leadingChrome + tabScrollOffset) / max(tabWidth, 1))
        guard index >= 0, index < documents.count else { return nil }
        let frame = tabFrame(at: index)
        if x >= frame.minX && x < frame.maxX {
            return documents[index]
        }
        return nil
    }

    private func tabFrame(for id: UUID) -> NSRect? {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return nil }
        return tabFrame(at: index)
    }

    private func tabButton(for id: UUID) -> NSButton? {
        tabClipView.subviews.compactMap { $0 as? NSButton }.first {
            $0.action == #selector(selectTab(_:)) && $0.identifier?.rawValue == id.uuidString
        }
    }

    private func closeButton(for id: UUID) -> NSButton? {
        tabClipView.subviews.compactMap { $0 as? NSButton }.first {
            $0.identifier?.rawValue == "close." + id.uuidString
        }
    }

    private func isPointOnCloseButton(_ point: NSPoint, documentID: UUID) -> Bool {
        guard let frame = tabFrame(for: documentID) else { return false }
        let close = NSRect(x: frame.maxX - 22, y: 9, width: 14, height: 14)
        return close.contains(point)
    }

    private func snapshotTab(id: UUID) -> NSImage {
        let size = NSSize(width: tabWidth, height: 31)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: size).fill()
        let title = documents.first(where: { $0.id == id })?.displayTitle ?? "Tab"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor
        ]
        (title as NSString).draw(at: NSPoint(x: 10, y: 8), withAttributes: attrs)
        image.unlockFocus()
        return image
    }

    @objc private func toggleSidebar() { onToggleSidebar?() }
    @objc private func newFile() { onNewFile?() }

    @objc private func closeCurrentTab() {
        if let id = selectedID { onClose?(id) }
    }

    @objc private func contextRename(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onRename?(id)
    }

    @objc private func contextMoveLeft(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let index = documents.firstIndex(where: { $0.id == id }),
              index > 0 else { return }
        onSelect?(id)
        onReorder?(id, index - 1)
    }

    @objc private func contextMoveRight(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let index = documents.firstIndex(where: { $0.id == id }),
              index < documents.count - 1 else { return }
        onSelect?(id)
        onReorder?(id, index + 2)
    }

    @objc private func contextClose(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onClose?(id)
    }

    @objc private func contextCloseOthers(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onCloseOthers?(id)
    }

    @objc private func contextMoveToNewWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        let screen = NSEvent.mouseLocation
        onDetach?(id, screen)
    }

    @objc private func contextMergeInto(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: Any],
              let id = info["id"] as? UUID,
              let target = info["window"] as? MainWindowController else { return }
        onMergeInto?(id, target)
    }

    @objc private func selectTab(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        onSelect?(id)
    }

    @objc private func closeTab(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let uuid = raw.hasPrefix("close.") ? String(raw.dropFirst(6)) : raw
        guard let id = UUID(uuidString: uuid) else { return }
        onClose?(id)
    }
}

/// Clips overflowing tabs and forwards empty-area drags so the strip can be panned.
private final class TabClipView: NSView {
    weak var owner: TabBarView?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { owner?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { owner?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { owner?.mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) { owner?.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { owner?.otherMouseDown(with: event) }
    override func scrollWheel(with event: NSEvent) { owner?.scrollWheel(with: event) }
}

/// Forwards press/drag to the tab bar so tabs can be panned, reordered, or torn off.
/// NSButton otherwise swallows mouseDragged, and the title-bar area would move the window.
private final class TabChromeButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func tabBar() -> TabBarView? {
        var ancestor: NSView? = superview
        while let view = ancestor {
            if let match = view as? TabBarView { return match }
            ancestor = view.superview
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let bar = tabBar() else {
            super.mouseDown(with: event)
            return
        }
        bar.mouseDown(with: event)
        var keepGoing = true
        while keepGoing {
            guard let next = window?.nextEvent(
                matching: [.leftMouseUp, .leftMouseDragged]
            ) else { break }
            switch next.type {
            case .leftMouseDragged:
                bar.mouseDragged(with: next)
                if bar.isTabDraggingSessionActive {
                    keepGoing = false
                }
            case .leftMouseUp:
                bar.mouseUp(with: next)
                keepGoing = false
            default:
                keepGoing = false
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        tabBar()?.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        tabBar()?.mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        tabBar()?.rightMouseDown(with: event)
    }
}
