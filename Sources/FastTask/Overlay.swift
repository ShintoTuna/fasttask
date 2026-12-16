import AppKit
import ApplicationServices

@MainActor
final class Overlay: NSObject, NSTextViewDelegate, NSWindowDelegate {
    private(set) var store: EntryStore
    private let drafts: Drafts
    let panel: CapturePanel
    let history = UndoManager()
    private let panes: [Pane: PaneView]
    private let pinButton = NSButton()
    private let warning = smallLabel("")
    private let saveStatus = smallLabel("✓ Saved")
    private let keyboardHelp = smallLabel("↑↓ Navigate     ⌥↑↓ Move block     ⇧↩ New line     ⌘↩ Act     ⌘⌫ Delete     Esc Hide")
    private let deletePrompt = smallLabel("Press ⌘⌫ again to delete this entry")
    private var saveConfirmation: Task<Void, Never>?
    private weak var confirmedRow: BlockRow?
    private var deleteConfirmation: Task<Void, Never>?
    private var pendingDeletion: BlockAddress?
    private var rows: [BlockAddress: BlockRow] = [:]
    private var bases: [BlockAddress: Entry] = [:]
    private var pending: [BlockAddress: String] = [:]
    private var active = BlockAddress(pane: .dump) {
        didSet {
            if oldValue != active { clearDeleteConfirmation() }
        }
    }
    private(set) var pinned = false
    private var expanded = false
    private var previousApp: NSRunningApplication?
    private var detailDay: Date?

    init(store: EntryStore, drafts: Drafts) {
        self.store = store
        self.drafts = drafts
        panes = Dictionary(uniqueKeysWithValues: Pane.allCases.map { ($0, PaneView($0)) })
        panel = CapturePanel(
            contentRect: NSRect(x: 0, y: 0, width: 770, height: 490),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        super.init()
        panel.title = "FastTask"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
        panel.animationBehavior = .none
        panel.delegate = self
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.handleKey = { [weak self] in self?.handle($0) ?? false }
        for (pane, view) in panes {
            view.onDrop = { [weak self] address, next in
                self?.drop(address, into: pane, before: next) ?? false
            }
        }
        configureLayout()
        render()
    }

    private func configureLayout() {
        let backdrop = OverlayBackdrop()
        panel.contentView = backdrop

        let brand = NSTextField(labelWithString: "FastTask")
        brand.font = .systemFont(ofSize: 13, weight: .semibold)
        pinButton.isBordered = false
        pinButton.font = .systemFont(ofSize: 12, weight: .medium)
        pinButton.imagePosition = .imageLeading
        pinButton.target = self
        pinButton.action = #selector(togglePin)
        updatePin()

        let top = NSStackView(views: [brand, NSView(), pinButton])
        top.alignment = .centerY
        let horizontal = NSBox()
        horizontal.boxType = .separator
        let vertical = NSBox()
        vertical.boxType = .separator
        let tasks = panes[.tasks]!
        let dump = panes[.dump]!
        tasks.completed.target = self
        tasks.completed.action = #selector(toggleCompleted)
        let footer = NSStackView(views: [keyboardHelp, deletePrompt, NSView(), saveStatus, warning])
        deletePrompt.identifier = NSUserInterfaceItemIdentifier("deletePrompt")
        deletePrompt.textColor = .labelColor
        deletePrompt.isHidden = true
        saveStatus.identifier = NSUserInterfaceItemIdentifier("saveStatus")
        saveStatus.setAccessibilityLabel("Saved")
        saveStatus.setContentCompressionResistancePriority(.required, for: .horizontal)
        saveStatus.isHidden = true
        warning.textColor = .systemOrange
        footer.alignment = .centerY
        for view in [top, horizontal, vertical, tasks, dump, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            backdrop.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 20),
            top.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -17),
            top.topAnchor.constraint(equalTo: backdrop.topAnchor),
            top.heightAnchor.constraint(equalToConstant: 46),
            horizontal.topAnchor.constraint(equalTo: top.bottomAnchor),
            horizontal.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            horizontal.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            vertical.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            vertical.topAnchor.constraint(equalTo: horizontal.bottomAnchor),
            vertical.bottomAnchor.constraint(equalTo: footer.topAnchor),
            tasks.topAnchor.constraint(equalTo: horizontal.bottomAnchor),
            tasks.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            tasks.trailingAnchor.constraint(equalTo: vertical.leadingAnchor),
            tasks.bottomAnchor.constraint(equalTo: footer.topAnchor),
            dump.topAnchor.constraint(equalTo: tasks.topAnchor),
            dump.leadingAnchor.constraint(equalTo: vertical.trailingAnchor),
            dump.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            dump.bottomAnchor.constraint(equalTo: tasks.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 19),
            footer.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -19),
            footer.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    func switchStore(to store: EntryStore) -> Bool {
        guard flush() else { return false }
        clearDeleteConfirmation()
        history.removeAllActions()
        self.store = store
        expanded = false
        active = BlockAddress(pane: .dump)
        render(refocus: panel.isVisible)
        return true
    }

    func poll() {
        guard flush() else { return }
        do {
            if try store.refresh() {
                clearDeleteConfirmation()
                render(refocus: panel.isVisible)
            }
            if panel.isVisible, detailDay != Calendar.autoupdatingCurrent.startOfDay(for: Date()) {
                highlight()
            }
            setWarning(nil)
        } catch {
            setWarning(error)
        }
    }

    func show(on screen: NSScreen?) {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        poll()
        expanded = false
        active = BlockAddress(pane: .dump)
        render()
        if let screen {
            let visible = screen.visibleFrame.insetBy(dx: 12, dy: 12)
            let width = min(770, visible.width)
            let height = min(490, visible.height)
            panel.setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                                  width: width, height: height), display: true)
        } else {
            panel.center()
        }
        focus(active)
        panel.orderFrontRegardless()
        panel.makeKey()
        focus(active)
    }

    func prepareToQuit() -> Bool { flush() }

    func hide() {
        clearSaveConfirmation()
        clearDeleteConfirmation()
        _ = flush()
        guard panel.isVisible else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let stillUsingPanel = panel.isKeyWindow || NSApp.isActive
        let appToRestore = stillUsingPanel ? previousApp : nil
        previousApp = nil
        panel.orderOut(nil)
        pinned = false
        updatePin()
        if let appToRestore, !appToRestore.isTerminated,
           front?.processIdentifier == appToRestore.processIdentifier || front?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            if #available(macOS 14, *) {
                NSApp.yieldActivation(to: appToRestore)
                appToRestore.activate()
            } else {
                appToRestore.activate(options: .activateIgnoringOtherApps)
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        clearDeleteConfirmation()
        // A pinned overlay remains in place when a different window takes keyboard focus.
        DispatchQueue.main.async { [weak self] in
            guard let self, panel.isVisible, !panel.isKeyWindow, !pinned else { return }
            hide()
        }
    }

    func toggle(on screen: NSScreen?) {
        panel.isVisible ? hide() : show(on: screen)
    }

    @objc private func togglePin() {
        clearDeleteConfirmation()
        pinned.toggle()
        updatePin()
    }

    private func updatePin() {
        pinButton.title = pinned ? "Pinned  ⌘P" : "Pin  ⌘P"
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: nil)
        pinButton.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        pinButton.setAccessibilityLabel(pinned ? "Unpin overlay" : "Pin overlay")
    }

    @objc private func toggleCompleted() {
        clearDeleteConfirmation()
        expanded.toggle()
        render(refocus: true)
    }

    private func row(at address: BlockAddress, text: String) -> BlockRow {
        if let row = rows[address] { return row }
        let editor = BlockEditor(address: address, text: text, history: history)
        editor.delegate = self
        if address.id == nil { editor.hint = address.pane.draftHint }
        editor.onFocus = { [weak self, weak editor] in
            guard let self, let address = editor?.address else { return }
            active = address
            highlight()
        }
        let row = BlockRow(editor: editor)
        row.onClick = { [weak self, weak editor] in
            guard let self, let editor else { return }
            clearDeleteConfirmation()
            focus(editor.address, selection: editor.selectedRange())
            if editor.address.id != nil && editor.address.pane == .tasks {
                transition(delete: false, expectedAddress: editor.address)
            }
        }
        rows[address] = row
        return row
    }

    private func render(refocus: Bool = false, deleting deletedAddress: BlockAddress? = nil) {
        var keep = Set<BlockAddress>()
        let selection = rows[active]?.editor.selectedRange()
        for pane in Pane.allCases {
            let draft = BlockAddress(pane: pane)
            keep.insert(draft)
            let entries = store.entries(in: pane)
            let open = entries.filter { !$0.completed }
            let done = entries.filter(\.completed)
            let paneView = panes[pane]!
            var visible: [NSView] = [row(at: draft, text: drafts[pane])]
            for entry in open + done {
                let address = BlockAddress(pane: pane, id: entry.id)
                keep.insert(address)
                let block = row(at: address, text: entry.text)
                if pending[address] == nil {
                    if block.editor.string != entry.text {
                        // AppKit's undo ranges refer to the previous text.
                        history.removeAllActions(withTarget: block.editor)
                        block.editor.setText(entry.text)
                    }
                    bases[address] = entry
                }
                if !entry.completed { visible.append(block) }
            }
            if pane == .tasks {
                visible.append(paneView.completed)
                if expanded {
                    visible.append(contentsOf: done.compactMap { rows[BlockAddress(pane: pane, id: $0.id)] })
                }
            }
            let deletedRow = deletedAddress.flatMap { $0.pane == pane ? rows[$0] : nil }
            paneView.show(visible, total: open.count, completedTotal: done.count, expanded: expanded, deleting: deletedRow)
        }
        for address in Array(rows.keys) where !keep.contains(address) {
            if let editor = rows.removeValue(forKey: address)?.editor { history.removeAllActions(withTarget: editor) }
            bases.removeValue(forKey: address)
        }
        if refocus { focus(active, selection: selection) }
        highlight()
    }

    private func highlight() {
        let now = Date()
        detailDay = Calendar.autoupdatingCurrent.startOfDay(for: now)
        for (address, row) in rows { row.update(entry: bases[address], focused: address == active, now: now) }
    }

    private func focus(_ address: BlockAddress, selection: NSRange? = nil,
                       enteringAt lineEntry: (top: Bool, x: CGFloat)? = nil) {
        let draft = BlockAddress(pane: address.pane)
        let target = rows[address]?.superview == nil ? draft : address
        guard let editor = rows[target]?.editor else { return }
        if active != target { rows[active]?.editor.breakUndoCoalescing() }
        active = target
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.makeFirstResponder(editor)
        if let lineEntry, let line = editor.edgeLine(atTop: lineEntry.top) {
            let index = editor.characterIndexForInsertion(at: NSPoint(x: lineEntry.x, y: line.midY))
            editor.setSelectedRange(editor.clamp(NSRange(location: index, length: 0)),
                                    affinity: lineEntry.top ? .upstream : .downstream, stillSelecting: false)
        } else {
            let end = (editor.string as NSString).length
            editor.setSelectedRange(editor.clamp(selection ?? NSRange(location: end, length: 0)))
        }
        editor.scrollRangeToVisible(editor.selectedRange())
        highlight()
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = notification.object as? BlockEditor else { return }
        clearSaveConfirmation()
        clearDeleteConfirmation()
        editor.restyle()
        let address = editor.address
        if address.id == nil {
            drafts[address.pane] = editor.string
        } else {
            pending[address] = editor.string
            _ = flush()
        }
    }

    @discardableResult
    private func flush() -> Bool {
        var shouldRender = false
        for (address, text) in pending {
            guard let base = bases[address] else { continue }
            do {
                let saved = try store.edit(base, text: text, in: address.pane)
                pending.removeValue(forKey: address)
                if saved.id != address.id {
                    let revised = BlockAddress(pane: address.pane, id: saved.id)
                    if let row = rows.removeValue(forKey: address) {
                        row.editor.address = revised
                        rows[revised] = row
                    }
                    if active == address { active = revised }
                    bases.removeValue(forKey: address)
                    bases[revised] = saved
                } else {
                    bases[address] = saved
                }
                shouldRender = true
                setWarning(nil)
            } catch {
                if shouldRender { render(refocus: panel.isVisible) }
                setWarning(error)
                return false
            }
        }
        if shouldRender { render(refocus: panel.isVisible) }
        return true
    }

    private func setWarning(_ error: Error?) {
        if error != nil {
            clearSaveConfirmation()
            clearDeleteConfirmation()
        }
        warning.stringValue = error == nil ? "" : "Markdown unavailable"
        warning.toolTip = error?.localizedDescription
        warning.isHidden = error == nil
    }

    private func saveAndFinish() {
        guard flush() else { return }
        let draft = BlockAddress(pane: active.pane)
        var savedRow: BlockRow?
        if active.id == nil {
            let text = drafts[active.pane]
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if pinned { focus(draft) } else { hide() }
                return
            }
            let id: UUID
            do { id = try store.add(text, in: draft.pane) } catch { setWarning(error); return }
            if let editor = rows[draft]?.editor {
                editor.breakUndoCoalescing()
                history.removeAllActions(withTarget: editor)
                editor.setText("")
            }
            drafts[draft.pane] = ""
            render(refocus: !pinned)
            savedRow = rows[BlockAddress(pane: draft.pane, id: id)]
            setWarning(nil)
        }
        if pinned { focus(draft) }
        showSaveConfirmation(for: savedRow, thenHide: !pinned)
    }

    private func showSaveConfirmation(for row: BlockRow?, thenHide: Bool) {
        clearSaveConfirmation()
        saveStatus.isHidden = false
        confirmedRow = row
        panel.contentView?.layoutSubtreeIfNeeded()
        row?.pulseSaveBorder()
        saveConfirmation = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(thenHide ? 460 : 1000))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            if thenHide && !pinned { hide() } else { clearSaveConfirmation() }
        }
    }

    private func clearSaveConfirmation() {
        saveConfirmation?.cancel()
        saveConfirmation = nil
        confirmedRow?.clearSaveBorder()
        confirmedRow = nil
        saveStatus.isHidden = true
    }

    @discardableResult
    private func navigate(_ offset: Int, from editor: BlockEditor? = nil) -> Bool {
        let ordered = panes[active.pane]!.visibleBlocks
        guard let index = ordered.firstIndex(of: active), ordered.indices.contains(index + offset) else { return false }
        let next = ordered[index + offset]
        if let editor {
            guard let caret = editor.caretRect, let line = editor.edgeLine(atTop: offset < 0),
                  caret.midY >= line.minY, caret.midY <= line.maxY else { return false }
            focus(next, enteringAt: (top: offset > 0, x: caret.minX))
        } else {
            focus(next)
        }
        return true
    }

    private func drop(_ address: BlockAddress, into pane: Pane, before next: UUID?) -> Bool {
        clearDeleteConfirmation()
        guard flush(), let id = address.id else { return false }
        do {
            let original = try store.move(id, from: address.pane, to: pane, before: next)
            render(refocus: original == nil)
            guard let original else { return false }
            focus(BlockAddress(pane: pane, id: id))
            registerMoveUndo(original)
            return true
        } catch {
            setWarning(error)
            return false
        }
    }

    private func registerMoveUndo(_ position: EntryPosition) {
        history.registerUndo(withTarget: self) { overlay in
            guard overlay.flush() else { return }
            do {
                let inverse = try overlay.store.restore(position, removing: position.entry.id)
                if position.entry.completed { overlay.expanded = true }
                overlay.render()
                overlay.focus(BlockAddress(pane: position.pane, id: position.entry.id))
                if let inverse { overlay.registerMoveUndo(inverse) }
            } catch { overlay.setWarning(error) }
        }
        history.setActionName("Move")
    }

    private func move(_ offset: Int) {
        guard flush(), let id = active.id else { return }
        do {
            try store.move(id, by: offset, in: active.pane)
            render(refocus: true)
        } catch { setWarning(error) }
    }

    private func showCompleted() {
        expanded = true
        render()
        let completed = store.entries(in: .tasks).filter(\.completed)
        let mostRecent = completed.max { ($0.completedAt ?? "") < ($1.completedAt ?? "") }
        focus(BlockAddress(pane: .tasks, id: mostRecent?.id))
    }

    private func confirmDeletion(of address: BlockAddress) {
        if pendingDeletion == address {
            clearDeleteConfirmation()
            transition(delete: true, expectedAddress: address)
            return
        }
        clearSaveConfirmation()
        pendingDeletion = address
        keyboardHelp.isHidden = true
        deletePrompt.isHidden = false
        NSAccessibility.post(element: deletePrompt, notification: .announcementRequested, userInfo: [
            .announcement: deletePrompt.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        deleteConfirmation = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clearDeleteConfirmation()
        }
    }

    private func clearDeleteConfirmation() {
        guard pendingDeletion != nil else { return }
        deleteConfirmation?.cancel()
        deleteConfirmation = nil
        pendingDeletion = nil
        deletePrompt.isHidden = true
        keyboardHelp.isHidden = false
    }

    private func transition(delete: Bool, expectedAddress: BlockAddress? = nil) {
        guard flush(), expectedAddress == nil || active == expectedAddress,
              let id = active.id, let entry = bases[active] else { return }
        let address = active
        let selection = rows[address]?.editor.selectedRange()
        let entries = store.entries(in: address.pane)
        let group = delete && expanded ? entries.filter { !$0.completed } + entries.filter(\.completed)
            : entries.filter { $0.completed == entry.completed }
        let index = group.firstIndex { $0.id == id }
        let neighbor = index.flatMap { position in
            group.dropFirst(position + 1).first ?? (position > 0 ? group[position - 1] : nil)
        }
        rows[address]?.editor.breakUndoCoalescing()
        do {
            guard let original = try store.transition(id, in: address.pane, delete: delete) else {
                render(refocus: true)
                return
            }
            // Drop undo for editors detached by this operation before registering its inverse.
            let action = delete ? "Delete" : (address.pane == .dump ? "Promote" : (entry.completed ? "Reopen" : "Complete"))
            render(deleting: delete ? address : nil)
            history.registerUndo(withTarget: self) {
                $0.restore(original, delete: delete, selection: selection)
            }
            history.setActionName(action)
            if !delete && address.pane == .tasks && entry.completed {
                focus(address, selection: selection)
            } else {
                focus(BlockAddress(pane: address.pane, id: neighbor?.id))
            }
        } catch { setWarning(error) }
    }

    private func restore(_ original: EntryPosition, delete: Bool, selection: NSRange?) {
        guard flush() else { return }
        do {
            try store.restore(original, removing: delete ? nil : original.entry.id)
            if original.entry.completed { expanded = true }
            let address = BlockAddress(pane: original.pane, id: original.entry.id)
            render()
            focus(address, selection: selection)
            history.registerUndo(withTarget: self) { overlay in
                overlay.focus(address, selection: selection)
                overlay.transition(delete: delete)
            }
        } catch { setWarning(error) }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .option, .control, .command])
        let editor = panel.firstResponder as? BlockEditor
        if editor?.hasMarkedText() == true {
            clearDeleteConfirmation()
            return false
        }
        if event.keyCode == 51, modifiers == .command,
           let address = editor?.address, address.id != nil {
            if !event.isARepeat { confirmDeletion(of: address) }
            return true
        }
        clearDeleteConfirmation()
        switch (event.keyCode, modifiers) {
        case (53, []): hide()
        case (35, .command): togglePin()
        case (18, .command): focus(BlockAddress(pane: .tasks))
        case (19, .command): focus(BlockAddress(pane: .dump))
        case (18, [.command, .shift]): showCompleted()
        case (36, []), (76, []):
            if !event.isARepeat { saveAndFinish() }
        case (36, .shift), (76, .shift): editor?.insertNewlineIgnoringFieldEditor(nil)
        case (36, .command), (76, .command): transition(delete: false)
        case (51, [.command, .shift]), (117, [.command, .shift]): transition(delete: true)
        case (126, []): return navigate(-1, from: editor)
        case (125, []): return navigate(1, from: editor)
        case (126, [.command, .option]): navigate(-1)
        case (125, [.command, .option]): navigate(1)
        case (126, .option): move(-1)
        case (125, .option): move(1)
        case (6, .command): history.undo()
        case (6, [.command, .shift]): history.redo()
        default: return false
        }
        return true
    }

    static func focusedScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let primary = screens.first ?? NSScreen.main
        guard screens.count > 1, let primary, let front = NSWorkspace.shared.frontmostApplication,
              let window = focusedWindowFrame(for: front.processIdentifier) else { return primary }
        let top = primary.frame.maxY
        let appKit = CGRect(x: window.minX, y: top - window.maxY, width: window.width, height: window.height)
        func overlap(_ screen: NSScreen) -> CGFloat {
            let portion = appKit.intersection(screen.frame)
            return portion.isNull ? 0 : portion.width * portion.height
        }
        guard let screen = screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else {
            return primary
        }
        return screen
    }

    private static func focusedWindowFrame(for pid: pid_t) -> CGRect? {
        if AXIsProcessTrusted() {
            let app = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let window = value as! AXUIElement
                var positionValue: CFTypeRef?
                var sizeValue: CFTypeRef?
                var position = CGPoint.zero
                var size = CGSize.zero
                if AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
                   AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
                   let positionValue, let sizeValue, CFGetTypeID(positionValue) == AXValueGetTypeID(),
                   CFGetTypeID(sizeValue) == AXValueGetTypeID(),
                   AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
                   AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) {
                    return CGRect(origin: position, size: size)
                }
            }
        }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid
            && window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 1, rect.height > 1 else { continue }
            return rect
        }
        return nil
    }
}
