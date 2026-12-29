import AppKit

/// One row of the sidebar: a session as PanelController sees it (DESIGN §7.17).
struct SidebarItem {
    var name: String
    var harness: Harness
    /// The status to tint the logo with (done only while unseen).
    var status: AgentStatus
    /// Tooltip and accessibility label: name, agent and status, so status isn't color alone.
    var label: String
    /// Started by the chat above it: indented (DESIGN §9.19).
    var isThread = false
    /// A chat that gives its work to threads: marked with a branch symbol.
    var isParentChat = false
    /// An empty slot where a session is about to join (a pill hovering over the panel).
    var isPlaceholder = false

    static func placeholder() -> SidebarItem {
        SidebarItem(name: "", harness: .other, status: .idle, label: "New session", isPlaceholder: true)
    }
}

/// A pill's sessions and the recent chats, by folder, on the left of the expanded panel:
/// names with a status dot, scrolling when they don't fit (DESIGN §7.22). Its right edge
/// drags to resize it; narrower than `snapWidth` it closes to a rail showing only the
/// sessions' logos, and dragging the rail out opens it again (DESIGN §7.17).
final class SidebarView: NSView {
    /// With names: the default width, and the range a drag can set.
    static let width: CGFloat = 168
    static let minWidth: CGFloat = 120
    static let maxWidth: CGFloat = 360
    /// A drag that ends up narrower than this closes the sidebar to the rail.
    static let snapWidth: CGFloat = 96
    static let railWidth: CGFloat = 44
    static let rowHeight: CGFloat = 28
    static let rowSpacing: CGFloat = 2
    static let headerHeight: CGFloat = 24
    /// Above every folder but the first.
    static let groupSpacing: CGFloat = 10
    /// Rows line up with the terminal's 8 pt inset on the left.
    static let leftInset: CGFloat = 8
    static let rightInset: CGFloat = 6

    var onSelect: ((Int) -> Void)?
    /// A past chat's row was clicked (its conversation id).
    var onOpenChat: ((String) -> Void)?
    /// A folder's header (fold or unfold), and its "Show N more" (the folder's key).
    var onToggleGroup: ((String) -> Void)?
    var onShowMore: ((String) -> Void)?
    var onClose: ((Int) -> Void)?
    var onRestart: ((Int) -> Void)?
    /// Rename… or a double-click; PanelController decides where the name is edited.
    var onRenameRequest: ((Int) -> Void)?
    /// A name typed in a row (nil: cancelled); then the terminal takes the keyboard back.
    var onRenamed: ((Int, String?) -> Void)?
    /// The right edge dragged to `width` (not yet snapped or clamped); `ended` on mouse-up.
    var onResize: ((_ width: CGFloat, _ ended: Bool) -> Void)?
    /// A double-click on the right edge: rail ⇄ names.
    var onToggleRail: (() -> Void)?
    /// A row dragged past the 3 pt threshold: true if it may move (DESIGN §7.19). Then every
    /// mouse move, and the mouse-up; the mouse is read from `NSEvent.mouseLocation`.
    var onRowDragBegan: ((Int) -> Bool)?
    var onRowDragMoved: (() -> Void)?
    var onRowDragEnded: (() -> Void)?

    /// Logos only, names as tooltips.
    var isRail = false {
        didSet {
            guard isRail != oldValue else { return }
            rows.forEach { $0.isRail = isRail }
            place()
        }
    }

    private let scrollView = NSScrollView()
    private let documentView = SidebarDocumentView()
    /// One per session, in the sessions' order (`groups` has the order they show in).
    private var rows: [SidebarRow] = []
    private var groups: [SidebarGroup] = []
    /// Folder headers, chats and "Show N more", reused from the top.
    private var textRows: [SidebarTextRow] = []
    private var placed: [(view: NSView, y: CGFloat, height: CGFloat)] = []
    private var contentHeight: CGFloat = 0
    private var canClose = false
    private var renameField: RenameField?
    private let resizeHandle = SidebarResizeHandle()

    override init(frame: NSRect) {
        super.init(frame: frame)
        resizeHandle.sidebar = self
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false  // only while the rows overflow (layout)
        scrollView.verticalScrollElasticity = .none
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = documentView
        scrollView.contentView.drawsBackground = false
        addSubview(scrollView)
        addSubview(resizeHandle)  // last: on top of the rows' right edge
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `hidden`: a row dragged out as a liquid blob, left blank in the list (DESIGN §7.19).
    /// Items in no group (the empty slots) show first.
    func update(_ items: [SidebarItem], groups: [SidebarGroup], selected: Int, canClose: Bool, hidden: Int? = nil) {
        self.canClose = canClose
        self.groups = groups
        while rows.count < items.count {
            let row = SidebarRow()
            row.sidebar = self
            row.isRail = isRail
            documentView.addSubview(row)
            rows.append(row)
        }
        while rows.count > items.count {
            rows.removeLast().removeFromSuperview()
        }
        for (index, item) in items.enumerated() {
            rows[index].index = index
            rows[index].show(item, selected: index == selected, canClose: canClose)
            rows[index].alphaValue = index == hidden ? 0 : 1
        }
        place()
    }

    /// Lists what shows, top to bottom: in the rail only the sessions.
    private func place() {
        placed = []
        contentHeight = 0
        var usedText = 0
        func add(_ view: NSView, _ height: CGFloat) {
            view.isHidden = false
            placed.append((view, contentHeight, height))
            contentHeight += height + Self.rowSpacing
        }
        func addText(_ style: SidebarTextRow.Style, _ title: String, height: CGFloat, tip: String? = nil,
                     folded: Bool = false, dot: NSColor? = nil, action: @escaping () -> Void) {
            if usedText == textRows.count {
                let row = SidebarTextRow()
                documentView.addSubview(row)
                textRows.append(row)
            }
            textRows[usedText].show(style, title, tip: tip, folded: folded, dot: dot, action: action)
            add(textRows[usedText], height)
            usedText += 1
        }
        rows.forEach { $0.isHidden = true }
        let grouped = Set(groups.flatMap(\.sessions))
        for (index, row) in rows.enumerated() where !grouped.contains(index) { add(row, Self.rowHeight) }
        for group in groups {
            let key = group.key
            if !isRail {
                if contentHeight > 0 { contentHeight += Self.groupSpacing }
                let hidden = group.isCollapsed ? group.sessions.compactMap { rows.indices.contains($0) ? rows[$0].status : nil } : []
                addText(.header, group.title, height: Self.headerHeight, tip: key.hasPrefix("/") ? Config.abbreviate(key) : nil,
                        folded: group.isCollapsed, dot: hidden.max { PanelController.urgency($0) < PanelController.urgency($1) }?.tint) {
                    [weak self] in self?.onToggleGroup?(key)
                }
                if group.isCollapsed { continue }
            }
            for index in group.sessions where rows.indices.contains(index) { add(rows[index], Self.rowHeight) }
            if isRail { continue }
            for chat in group.chats {
                addText(.chat, chat.title, height: Self.rowHeight, tip: chat.title) { [weak self] in self?.onOpenChat?(chat.id) }
            }
            if group.more > 0 {
                addText(.more, "Show \(group.more) more", height: Self.rowHeight) { [weak self] in self?.onShowMore?(key) }
            }
        }
        textRows[usedText...].forEach { $0.isHidden = true }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let rowWidth = bounds.width - Self.leftInset - Self.rightInset
        let height = contentHeight
        // Scrolling (wheel, bounce and scroller) only when the rows don't all fit.
        let overflows = height > scrollView.contentSize.height
        if overflows != scrolls {
            scrollView.hasVerticalScroller = overflows
            scrollView.verticalScrollElasticity = overflows ? .automatic : .none
            if !overflows { scrollView.contentView.scroll(to: .zero) }
        }
        documentView.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width,
                                    height: max(height, scrollView.contentSize.height))
        for (view, y, height) in placed {
            view.frame = NSRect(x: Self.leftInset, y: y, width: rowWidth, height: height)
        }
        // The gap between the rows and the terminal, plus a little of the rows.
        resizeHandle.frame = NSRect(x: bounds.width - Self.rightInset - 2, y: 0,
                                    width: Self.rightInset + 2, height: bounds.height)
        if let renameField, let row = rows.first(where: { $0.isRenaming }) {
            renameField.frame = row.renameFrame
        }
    }

    /// True while the rows overflow and can be scrolled.
    var scrolls: Bool { scrollView.hasVerticalScroller }

    /// Scrolls the selected row into view (e.g. after ⌘9 or a new session).
    func reveal(_ index: Int) {
        guard rows.indices.contains(index), !rows[index].isHidden else { return }
        layoutSubtreeIfNeeded()
        documentView.scrollToVisible(rows[index].frame)
    }

    // MARK: Row drag (DESIGN §7.19)

    /// The session row nearest to a screen point while it's over the sidebar, among those
    /// in `index`'s folder (a drag reorders within it), else nil.
    func rowSlot(atScreen point: NSPoint, dragging index: Int) -> Int? {
        guard let window, let group = groups.first(where: { $0.sessions.contains(index) }) else { return nil }
        let inWindow = window.convertPoint(fromScreen: point)
        guard bounds.contains(convert(inWindow, from: nil)) else { return nil }
        let y = documentView.convert(inWindow, from: nil).y
        return group.sessions.filter { rows.indices.contains($0) }
            .min { abs(rows[$0].frame.midY - y) < abs(rows[$1].frame.midY - y) }
    }

    /// What row `index` shows, and where it is on screen (for the drag image).
    func rowSnapshot(_ index: Int) -> (image: NSImage?, frame: NSRect) {
        guard rows.indices.contains(index), !rows[index].isHidden, let window else { return (nil, .zero) }
        layoutSubtreeIfNeeded()  // the row may have just been added or moved
        let row = rows[index]
        var image: NSImage?
        if let rep = row.bitmapImageRepForCachingDisplay(in: row.bounds) {
            row.cacheDisplay(in: row.bounds, to: rep)
            image = NSImage(size: row.bounds.size)
            image?.addRepresentation(rep)
        }
        return (image, window.convertToScreen(row.convert(row.bounds, to: nil)))
    }

    // MARK: Rename (DESIGN §7.17)

    /// Edits the name in the row (not in the rail, where there's no name to edit).
    @discardableResult
    func beginRename(at index: Int) -> Bool {
        guard !isRail, rows.indices.contains(index), !rows[index].isHidden, let window else { return false }
        endRename()
        let row = rows[index]
        row.isRenaming = true
        let field = RenameField(text: row.name, fontSize: 12)
        field.frame = row.renameFrame
        field.onEnd = { [weak self, weak row] text in
            guard let self, let row else { return }
            let index = row.index
            // Removed on the next turn: this runs inside the field's own end-editing.
            DispatchQueue.main.async { [weak self] in
                self?.endRename()
                self?.onRenamed?(index, text)
            }
        }
        row.superview?.addSubview(field)
        renameField = field
        window.makeFirstResponder(field)
        return true
    }

    private func endRename() {
        renameField?.removeFromSuperview()
        renameField = nil
        rows.forEach { $0.isRenaming = false }
    }

    // MARK: Actions

    fileprivate func rowClicked(_ row: SidebarRow, event: NSEvent) {
        if event.clickCount == 2 {
            onRenameRequest?(row.index)
        } else if event.clickCount == 1 {
            onSelect?(row.index)
        }
    }

    /// Right-click, or ⋯ (`button`; the menu opens under it).
    fileprivate func showMenu(for row: SidebarRow, event: NSEvent? = nil, under button: NSView? = nil) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (title, action) in [("Rename…", #selector(renameItem(_:))), ("Restart Agent", #selector(restartItem(_:))),
                                ("Close Session", #selector(closeItem(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = row.index
            item.isEnabled = action != #selector(closeItem(_:)) || canClose
            menu.addItem(item)
        }
        if let event {
            NSMenu.popUpContextMenu(menu, with: event, for: row)
        } else if let button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.height + 4 : -4), in: button)
        }
    }

    @objc private func renameItem(_ sender: NSMenuItem) { onRenameRequest?(sender.tag) }
    @objc private func restartItem(_ sender: NSMenuItem) { onRestart?(sender.tag) }
    @objc private func closeItem(_ sender: NSMenuItem) { onClose?(sender.tag) }

    override func rightMouseDown(with event: NSEvent) {}  // not the panel's menu over the sidebar's background
}

/// The sidebar's right edge: drag to resize (resize cursor), double-click for rail ⇄ names.
/// Widths come from screen coordinates, so the sidebar changing under the mouse doesn't
/// throw the drag off.
private final class SidebarResizeHandle: NSView {
    weak var sidebar: SidebarView?
    private var startMouse: CGFloat = 0
    private var startWidth: CGFloat = 0
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            dragging = false
            sidebar?.onToggleRail?()
            return
        }
        startMouse = NSEvent.mouseLocation.x
        startWidth = sidebar?.bounds.width ?? 0
        dragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        NSCursor.resizeLeftRight.set()
        sidebar?.onResize?(startWidth + NSEvent.mouseLocation.x - startMouse, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        sidebar?.onResize?(startWidth + NSEvent.mouseLocation.x - startMouse, true)
    }

    override func rightMouseDown(with event: NSEvent) {}
}

private final class SidebarDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// A folder's header, a past chat, or "Show N more": text that does one thing on a click.
private final class SidebarTextRow: NSView {
    enum Style { case header, chat, more }
    private let label = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private let dot = SidebarDot()
    private var style = Style.chat
    private var action: (() -> Void)?
    private var isHovering = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        label.lineBreakMode = .byTruncatingTail
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.unregisterDraggedTypes()
        for view in [label, chevron, dot] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ style: Style, _ title: String, tip: String?, folded: Bool, dot color: NSColor?, action: @escaping () -> Void) {
        self.style = style
        self.action = action
        label.stringValue = title
        label.font = style == .header ? .systemFont(ofSize: 11, weight: .medium) : .systemFont(ofSize: 12)
        label.textColor = style == .chat ? .secondaryLabelColor : .tertiaryLabelColor
        chevron.isHidden = style != .header
        chevron.image = NSImage(systemSymbolName: folded ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        dot.color = color
        toolTip = tip
        setAccessibilityLabel(style == .header ? "\(title), folder, \(folded ? "folded" : "unfolded")" : title)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let size = label.frame.size
        let x = SidebarRowMetrics.labelX
        let trailing: CGFloat = style == .header ? 34 : 8
        label.frame = NSRect(x: x, y: (bounds.height - size.height) / 2,
                             width: max(min(size.width, bounds.width - x - trailing), 0), height: size.height)
        chevron.frame = NSRect(x: label.frame.maxX + 3, y: (bounds.height - 10) / 2, width: 10, height: 10)
        dot.place(in: bounds)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isHovering && style != .header ? 0.05 : 0).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }
    private func setHovering(_ on: Bool) {
        isHovering = on
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 { action?() }
    }
    override func rightMouseDown(with event: NSEvent) {}
    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }
}

/// The status dot at a row's right end; nothing when idle.
private final class SidebarDot: NSView {
    static let size: CGFloat = 6
    var color: NSColor? {
        didSet {
            isHidden = color == nil
            needsDisplay = true
        }
    }

    func place(in row: NSRect) {
        frame = NSRect(x: row.width - Self.size - 10, y: (row.height - Self.size) / 2, width: Self.size, height: Self.size)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = Self.size / 2
        layer?.backgroundColor = color?.cgColor
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A session row: its name, a dot in its status color, ⋯ on hover; highlighted when selected.
/// An agent other than Claude has its logo on the right. In the rail, only the tinted logo.
private final class SidebarRow: NSView {
    weak var sidebar: SidebarView?
    var index = 0
    var isRail = false {
        didSet { applyLayout() }
    }
    var isRenaming = false {
        didSet { label.isHidden = isRenaming || isRail }
    }
    private(set) var name = ""
    private let logo = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let menuButton = FirstMouseButton()
    private let dot = SidebarDot()
    private(set) var status = AgentStatus.idle
    private var harness = Harness.claude
    private var isThread = false
    private var isParentChat = false
    private static let parentImage = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
    private var isSelected = false
    private var isHovering = false

    static let logoSize: CGFloat = 16

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.unregisterDraggedTypes()
        addSubview(logo)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
        addSubview(dot)
        menuButton.bezelStyle = .accessoryBarAction
        menuButton.isBordered = false
        menuButton.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Session Menu")
        menuButton.imagePosition = .imageOnly
        menuButton.contentTintColor = .secondaryLabelColor
        menuButton.target = self
        menuButton.action = #selector(menuClicked)
        menuButton.isHidden = true
        addSubview(menuButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ item: SidebarItem, selected: Bool, canClose: Bool) {
        name = item.name
        label.stringValue = item.name
        isPlaceholder = item.isPlaceholder
        status = item.status
        harness = item.harness
        isThread = item.isThread
        isParentChat = item.isParentChat
        dot.color = item.status.tint
        toolTip = item.label
        setAccessibilityLabel(item.label)
        setAccessibilitySelected(selected)
        isSelected = selected
        label.textColor = .labelColor
        applyLayout()
        needsDisplay = true
    }

    /// Where the rename field goes, in the document view's coordinates.
    var renameFrame: NSRect {
        NSRect(x: frame.minX + label.frame.minX - 3, y: frame.minY + (frame.height - 20) / 2,
               width: frame.width - label.frame.minX - 2, height: 20)
    }

    override func layout() {
        super.layout()
        applyLayout()
    }

    private func applyLayout() {
        let button: CGFloat = 18
        menuButton.frame = NSRect(x: bounds.width - button - 4, y: (bounds.height - button) / 2, width: button, height: button)
        dot.place(in: bounds)
        let size = isRail ? Self.logoSize : 12
        logo.frame = NSRect(x: isRail ? (bounds.width - size) / 2 : menuButton.frame.minX - size - 2,
                            y: (bounds.height - size) / 2, width: size, height: size)
        logo.image = isParentChat && !isRail ? Self.parentImage : HarnessLogo.image(for: harness, points: Self.logoSize)
        logo.isHidden = isPlaceholder || (!isRail && harness == .claude && !isParentChat)
        logo.contentTintColor = isRail ? status.tint ?? .labelColor : .tertiaryLabelColor
        let labelX = SidebarRowMetrics.labelX + (isThread ? 14 : 0)
        let right = logo.isHidden ? menuButton.frame.minX : logo.frame.minX
        label.sizeToFit()
        let labelHeight = label.frame.height
        label.frame = NSRect(x: labelX, y: (bounds.height - labelHeight) / 2,
                             width: max(right - 4 - labelX, 0), height: labelHeight)
        label.isHidden = isRail || isRenaming
        updateTrailing()
    }

    /// ⋯ while hovering, or on the selected row while it has no dot to show.
    private func updateTrailing() {
        let showsMenu = !isRail && !isPlaceholder && (isHovering || (isSelected && dot.color == nil))
        menuButton.isHidden = !showsMenu
        dot.isHidden = showsMenu || isRail || dot.color == nil
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        let alpha: CGFloat = isPlaceholder ? 0.06 : isSelected ? 0.12 : isHovering ? 0.05 : 0
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        layer?.borderWidth = isPlaceholder ? 1 : 0
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.25).cgColor
    }

    /// An empty slot (see `SidebarItem.isPlaceholder`): an outline, no logo or name.
    private var isPlaceholder = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateTrailing()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateTrailing()
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        if !menuButton.isHidden, menuButton.frame.contains(convert(point, from: superview)) { return menuButton }
        return self
    }

    /// Where a single click went down; a move past 3 pt from there drags the row.
    private var dragStart: NSPoint?
    private var dragging = false

    override func mouseDown(with event: NSEvent) {
        dragging = false
        dragStart = event.clickCount == 1 ? NSEvent.mouseLocation : nil
        sidebar?.rowClicked(self, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let sidebar else { return }
        if !dragging {
            let mouse = NSEvent.mouseLocation
            guard hypot(mouse.x - start.x, mouse.y - start.y) > 3 else { return }
            guard sidebar.onRowDragBegan?(index) == true else {
                dragStart = nil
                return
            }
            dragging = true
        }
        sidebar.onRowDragMoved?()
    }

    override func mouseUp(with event: NSEvent) {
        let ended = dragging
        dragging = false
        dragStart = nil
        if ended { sidebar?.onRowDragEnded?() }
    }

    override func rightMouseDown(with event: NSEvent) { sidebar?.showMenu(for: self, event: event) }
    override func accessibilityPerformPress() -> Bool {
        sidebar?.onSelect?(index)
        return true
    }

    @objc private func menuClicked() { sidebar?.showMenu(for: self, under: menuButton) }
}

/// An inline name editor (a sidebar row or the header): Return commits, Esc cancels, and
/// clicking elsewhere commits, as in Finder. `onEnd` gets the text, or nil if cancelled.
final class RenameField: NSTextField, NSTextFieldDelegate {
    var onEnd: ((String?) -> Void)?
    private var ended = false

    init(text: String, fontSize: CGFloat) {
        super.init(frame: .zero)
        stringValue = text
        font = .systemFont(ofSize: fontSize)
        isBordered = true
        isBezeled = true
        bezelStyle = .roundedBezel
        controlSize = .small
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        cell?.isScrollable = true
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            end(nil)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            end(stringValue)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        end(stringValue)
    }

    private func end(_ text: String?) {
        guard !ended else { return }
        ended = true
        onEnd?(text)
    }
}
