import AppKit

struct BlockAddress: Hashable {
    var pane: Pane
    var id: UUID? = nil
}

enum CaptureDateLabel {
    static func text(for date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent,
                     locale: Locale = .autoupdatingCurrent) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day
        if let days, (-6...0).contains(days) {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            formatter.unitsStyle = .full
            formatter.formattingContext = .beginningOfSentence
            return formatter.localizedString(from: DateComponents(day: days))
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}

final class CapturePanel: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

final class OverlayBackdrop: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        let surface = dark
            ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1)
            : NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1)
        surface.setFill()
        outline.fill()
        NSColor.labelColor.withAlphaComponent(0.20).setStroke()
        outline.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
func smallLabel(_ text: String, size: CGFloat = 11, weight: NSFont.Weight = .medium) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = .secondaryLabelColor
    label.lineBreakMode = .byTruncatingTail
    return label
}

final class BlockEditor: NSTextView {
    var address: BlockAddress
    var hint: String?
    weak var history: UndoManager?
    var onFocus: (() -> Void)?
    var onMeasure: (() -> Void)?
    private var measuredWidth: CGFloat = 0

    init(address: BlockAddress, text: String, history: UndoManager) {
        self.address = address
        self.history = history
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        insertionPointColor = .labelColor
        usesFindPanel = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        textContainerInset = NSSize(width: 0, height: 2)
        isVerticallyResizable = false
        isHorizontallyResizable = false
        setAccessibilityLabel(address.id == nil ? "\(address.pane.label) draft" : "\(address.pane.label) entry")
        setText(text)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var needsPanelToBecomeKey: Bool { true }
    override var undoManager: UndoManager? { history }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width != measuredWidth {
            measuredWidth = newSize.width
            onMeasure?()
        }
    }

    func setText(_ text: String) {
        let selected = selectedRange()
        textStorage?.replaceCharacters(in: NSRange(location: 0, length: textStorage?.length ?? 0), with: text)
        setSelectedRange(clamp(selected))
        restyle()
    }

    func clamp(_ range: NSRange) -> NSRange {
        let end = (string as NSString).length
        let start = min(range.location, end)
        return NSRange(location: start, length: min(range.length, end - start))
    }

    func restyle() {
        guard let storage = textStorage else { return }
        let title = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let body = NSFont.systemFont(ofSize: 13)
        let value = storage.string as NSString
        let newline = value.range(of: "\n").location
        let titleLength = newline == NSNotFound ? value.length : newline
        storage.beginEditing()
        storage.setAttributes(
            [.font: body, .foregroundColor: NSColor.secondaryLabelColor],
            range: NSRange(location: 0, length: value.length)
        )
        storage.setAttributes(
            [.font: title, .foregroundColor: NSColor.labelColor],
            range: NSRange(location: 0, length: titleLength)
        )
        storage.endEditing()
        typingAttributes = selectedRange().location <= titleLength
            ? [.font: title, .foregroundColor: NSColor.labelColor]
            : [.font: body, .foregroundColor: NSColor.secondaryLabelColor]
        needsDisplay = true
        onMeasure?()
    }

    var fittedHeight: CGFloat {
        guard let layoutManager, let textContainer, bounds.width > 0 else { return 22 }
        layoutManager.ensureLayout(for: textContainer)
        let contentHeight = max(layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY)
        return max(22, ceil(contentHeight) + textContainerInset.height * 2)
    }

    var caretRect: NSRect? {
        let selection = selectedRange()
        guard selection.length == 0, let window else { return nil }
        let screenRect = firstRect(forCharacterRange: selection, actualRange: nil)
        guard screenRect.height > 0 else { return nil }
        return convert(window.convertFromScreen(screenRect), from: nil)
    }

    func edgeLine(atTop: Bool) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let glyphs = layoutManager.glyphRange(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        let line: NSRect
        if glyphs.length == 0 || (!atTop && !extra.isEmpty) {
            line = extra
        } else {
            let index = atTop ? glyphs.location : NSMaxRange(glyphs) - 1
            line = layoutManager.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
        }
        return line.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let hint else { return }
        (hint as NSString).draw(at: NSPoint(x: 0, y: 2), withAttributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ])
    }
}

private final class EntryHandle: NSImageView, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("local.fasttask.entry")
    weak var row: BlockRow?
    private var start: NSPoint?

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        guard start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        row?.onClick?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let row, let id = row.editor.address.id,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4,
              let bitmap = row.bitmapImageRepForCachingDisplay(in: row.bounds) else { return }
        self.start = nil
        row.cacheDisplay(in: row.bounds, to: bitmap)
        let preview = NSImage(size: row.bounds.size)
        preview.addRepresentation(bitmap)
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: Self.type)
        let drag = NSDraggingItem(pasteboardWriter: item)
        drag.setDraggingFrame(convert(row.bounds, from: row), contents: preview)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

final class BlockRow: NSView {
    let editor: BlockEditor
    var onClick: (() -> Void)?
    private(set) var isCompleted = false
    private let icon = EntryHandle()
    private let detail = smallLabel("")
    private let editorHeight: NSLayoutConstraint
    private var focused = false
    private var saveBorder: CALayer?

    init(editor: BlockEditor) {
        self.editor = editor
        editorHeight = editor.heightAnchor.constraint(equalToConstant: 22)
        super.init(frame: .zero)
        icon.row = self
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        let column = NSStackView(views: [editor, detail])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 3
        column.setHuggingPriority(.defaultLow, for: .horizontal)
        icon.translatesAutoresizingMaskIntoConstraints = false
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(column)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            column.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            editor.widthAnchor.constraint(equalTo: column.widthAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            editorHeight
        ])
        editor.onMeasure = { [weak self] in
            guard let self else { return }
            editorHeight.constant = self.editor.fittedHeight
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func pulseSaveBorder() {
        wantsLayer = true
        let border = CALayer()
        border.frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        border.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        border.cornerRadius = 9
        border.borderWidth = 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            border.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        }
        border.opacity = 0
        layer?.addSublayer(border)
        saveBorder = border

        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        pulse.values = [0.8, 1, 1, 0]
        pulse.keyTimes = [0, 0.15, 0.35, 1]
        pulse.duration = 0.42
        border.add(pulse, forKey: "saveBorderPulse")
    }

    func clearSaveBorder() {
        saveBorder?.removeFromSuperlayer()
        saveBorder = nil
    }

    func update(entry: Entry?, focused: Bool, now: Date) {
        self.focused = focused
        isCompleted = entry?.completed == true
        icon.toolTip = entry == nil ? nil : (editor.address.pane == .dump
            ? "Drag to reorder or move to Tasks" : "Click to complete or reopen. Drag to reorder or move to Dump.")
        let symbol: String
        if let entry {
            symbol = editor.address.pane == .dump ? "text.alignleft"
                : (entry.completed ? "checkmark.circle.fill" : "circle")
        } else {
            symbol = "plus"
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = focused ? .controlAccentColor : .secondaryLabelColor
        let date = entry?.captureDate.map { CaptureDateLabel.text(for: $0, now: now) }
        detail.stringValue = [entry?.conflict == true ? "Conflict copy" : nil, date]
            .compactMap { $0 }.joined(separator: "   ·   ")
        detail.textColor = entry?.conflict == true ? .systemOrange : .secondaryLabelColor
        detail.isHidden = detail.stringValue.isEmpty
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard focused || editor.address.id == nil else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        if focused {
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            shape.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.65).setStroke()
            shape.stroke()
        } else {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            shape.fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class FlippedDocument: NSView {
    override var isFlipped: Bool { true }
}

private final class DeletedRowImage: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class PaneView: NSView {
    var onDrop: ((BlockAddress, UUID?) -> Bool)?
    private let pane: Pane
    private let marker = NSView()
    let stack = NSStackView()
    let completed = NSButton(title: "", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let count = smallLabel("")
    private let deletionDuration: TimeInterval = 0.18
    private weak var deletionSnapshot: DeletedRowImage?
    private var displayed: [NSView] = []
    private var rowWidths: [NSLayoutConstraint] = []

    var visibleBlocks: [BlockAddress] {
        displayed.compactMap { ($0 as? BlockRow)?.editor.address }
    }

    init(_ pane: Pane) {
        self.pane = pane
        super.init(frame: .zero)
        registerForDraggedTypes([EntryHandle.type])
        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        let title = NSTextField(labelWithString: pane.label)
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let key = smallLabel(pane == .tasks ? "⌘1" : "⌘2")
        key.setContentHuggingPriority(.required, for: .horizontal)
        let header = NSStackView(views: [title, count, NSView(), key])
        header.alignment = .firstBaseline
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        document.addSubview(stack)
        completed.isBordered = false
        completed.alignment = .left
        completed.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(header)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 17),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 19),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -19),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func target(_ sender: NSDraggingInfo) -> (BlockAddress, UUID?)? {
        marker.removeFromSuperview()
        guard let handle = sender.draggingSource as? EntryHandle, handle.window === window,
              let source = handle.row, let document = scroll.documentView,
              let draft = displayed.first else { return nil }
        let address = source.editor.address
        let done = pane == .tasks && source.isCompleted
        let y = document.convert(sender.draggingLocation, from: nil).y
        let divider = completed.convert(completed.bounds, to: document)
        if pane == .tasks && (done ? y < divider.minY : y > divider.maxY && displayed.last !== completed) {
            return nil
        }
        let group = displayed.compactMap { $0 as? BlockRow }.filter {
            $0.editor.address.id != nil && $0.isCompleted == done && $0 !== source
        }
        let next = group.first { y < $0.convert($0.bounds, to: document).midY }
        let previous = (group.last as NSView?) ?? (done ? completed : draft)
        let line = next.map { $0.convert($0.bounds, to: document).minY - 2 }
            ?? (previous.convert(previous.bounds, to: document).maxY + 2)
        marker.frame = NSRect(x: 12, y: line - 1, width: max(0, document.bounds.width - 24), height: 2)
        document.addSubview(marker)
        return (address, next?.editor.address.id)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let event = NSApp.currentEvent { _ = scroll.documentView?.autoscroll(with: event) }
        return target(sender) == nil ? [] : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { marker.removeFromSuperview() }
    override func draggingEnded(_ sender: NSDraggingInfo) { marker.removeFromSuperview() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { marker.removeFromSuperview() }
        guard let (source, next) = target(sender) else { return false }
        return onDrop?(source, next) == true
    }

    func show(_ views: [NSView], total: Int, completedTotal: Int = 0, expanded: Bool = false,
              deleting deletedRow: BlockRow? = nil) {
        count.stringValue = String(total)
        let direction = expanded ? "▾" : "▸"
        completed.title = "\(direction)  Completed  \(completedTotal)"
        guard views != displayed else { return }
        deletionSnapshot?.removeFromSuperview()
        var oldPositions: [NSView: CGFloat] = [:]
        if let deletedRow, deletedRow.superview === stack, window?.isVisible == true,
           let document = scroll.documentView,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layoutSubtreeIfNeeded()
            oldPositions = Dictionary(uniqueKeysWithValues: displayed.map { ($0, $0.convert($0.bounds, to: document).midY) })
            animateRemovedRow(deletedRow, in: document)
        }
        NSLayoutConstraint.deactivate(rowWidths)
        for view in displayed {
            view.layer?.removeAnimation(forKey: "closeDeletionGap")
            view.removeFromSuperview()
        }
        for view in views { stack.addArrangedSubview(view) }
        rowWidths = views.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) }
        NSLayoutConstraint.activate(rowWidths)
        displayed = views
        if !oldPositions.isEmpty, let document = scroll.documentView {
            layoutSubtreeIfNeeded()
            for view in views where view.bounds.intersects(view.visibleRect) {
                guard let oldY = oldPositions[view] else { continue }
                let offset = oldY - view.convert(view.bounds, to: document).midY
                guard offset != 0 else { continue }
                view.wantsLayer = true
                guard let layer = view.layer else { continue }
                let parentIsFlipped = layer.superlayer?.isGeometryFlipped ?? stack.isFlipped
                let slide = CABasicAnimation(keyPath: "position.y")
                slide.isAdditive = true
                slide.fromValue = document.isFlipped == parentIsFlipped ? offset : -offset
                slide.toValue = 0
                slide.duration = deletionDuration
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(slide, forKey: "closeDeletionGap")
            }
        }
    }

    private func animateRemovedRow(_ row: BlockRow, in document: NSView) {
        let visible = row.bounds.intersection(row.visibleRect)
        guard !visible.isEmpty,
              let bitmap = row.bitmapImageRepForCachingDisplay(in: visible) else { return }
        row.cacheDisplay(in: visible, to: bitmap)
        let image = NSImage(size: visible.size)
        image.addRepresentation(bitmap)
        let snapshot = DeletedRowImage(frame: row.convert(visible, to: document))
        snapshot.image = image
        snapshot.imageScaling = .scaleAxesIndependently
        snapshot.setAccessibilityElement(false)
        document.addSubview(snapshot, positioned: .above, relativeTo: stack)
        deletionSnapshot = snapshot
        NSAnimationContext.runAnimationGroup { context in
            context.duration = deletionDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            // The scroll document is flipped, so shrinking from this origin keeps the top fixed.
            snapshot.animator().setFrameSize(NSSize(width: snapshot.frame.width, height: 1))
            snapshot.animator().alphaValue = 0
        } completionHandler: {
            snapshot.removeFromSuperview()
        }
    }
}
