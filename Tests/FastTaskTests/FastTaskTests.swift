import AppKit
import XCTest
@testable import FastTask

final class FastTaskTests: XCTestCase {
    @MainActor
    func testClickTaskHandleAndDropIntoEmptyDump() throws {
        _ = NSApplication.shared
        let store = try EntryStore(folder: temporaryFolder())
        let id = try store.add("Click me", in: .tasks)
        let suite = "local.fasttask.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let overlay = Overlay(store: store, drafts: Drafts(defaults: defaults))
        overlay.show(on: NSScreen.main)
        defer { overlay.hide() }
        let content = try XCTUnwrap(overlay.panel.contentView)
        func panes(in view: NSView) -> [PaneView] {
            if let pane = view as? PaneView { return [pane] }
            return view.subviews.flatMap { panes(in: $0) }
        }
        let tasks = try XCTUnwrap(panes(in: content).first { $0.visibleBlocks.first?.pane == .tasks })
        let dump = try XCTUnwrap(panes(in: content).first { $0.visibleBlocks.first?.pane == .dump })
        func clickHandle() throws {
            content.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(tasks.stack.arrangedSubviews.compactMap { $0 as? BlockRow }
                .first { $0.editor.address.id == id })
            let icon = try XCTUnwrap(row.subviews.first { $0 is NSImageView })
            let point = icon.convert(NSPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: nil)
            XCTAssertTrue(content.hitTest(point) === icon)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: overlay.panel.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { icon.mouseDown(with: event) } else { icon.mouseUp(with: event) }
            }
        }
        try clickHandle()
        XCTAssertEqual(store.entry(id, in: .tasks)?.completed, true)
        tasks.completed.performClick(nil)
        try clickHandle()
        XCTAssertEqual(store.entry(id, in: .tasks)?.completed, false)
        XCTAssertEqual(dump.onDrop?(BlockAddress(pane: .tasks, id: id), nil), true)
        XCTAssertEqual(store.entry(id, in: .dump)?.text, "Click me")
        XCTAssertNil(store.entry(id, in: .tasks))
    }

    func testDragReorderAndTransfer() throws {
        let folder = try temporaryFolder()
        let store = try EntryStore(folder: folder)
        let c = try store.add("C", in: .tasks)
        let b = try store.add("B", in: .tasks)
        let a = try store.add("A\nhttps://example.org", in: .tasks)
        let note = try store.add("Note", in: .dump)
        let first = try XCTUnwrap(store.move(a, from: .tasks, to: .tasks, before: nil))
        XCTAssertEqual(store.entries(in: .tasks).map(\.id), [b, c, a])
        let last = try XCTUnwrap(store.restore(first, removing: a))
        XCTAssertEqual(store.entries(in: .tasks).map(\.id), [a, b, c])
        try store.restore(last, removing: a)
        XCTAssertEqual(store.entries(in: .tasks).map(\.id), [b, c, a])
        XCTAssertNil(try store.move(a, from: .tasks, to: .dump, before: UUID()))
        _ = try store.transition(a, in: .tasks)
        let task = try XCTUnwrap(store.move(a, from: .tasks, to: .dump, before: note))
        let reopened = try EntryStore(folder: folder)
        XCTAssertEqual(reopened.entries(in: .dump).map(\.text), ["A\nhttps://example.org", "Note"])
        XCTAssertNotNil(reopened.entries(in: .dump).first?.captured)
        XCTAssertNil(store.entry(a, in: .tasks))
        let dump = try XCTUnwrap(store.restore(task, removing: a))
        XCTAssertEqual(store.entry(a, in: .tasks), task.entry)
        try store.restore(dump, removing: a)
        _ = try store.move(a, from: .dump, to: .tasks, before: c)
        XCTAssertEqual(store.entries(in: .tasks).map(\.id), [b, a, c])
        XCTAssertNil(store.entry(a, in: .tasks)?.captured)
        XCTAssertEqual(store.entry(a, in: .tasks)?.completed, false)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testMarkdownRoundTripWithHandWrittenContent() throws {
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("tasks.md")
        let original = "\u{FEFF}# Weekend\r\n\r\n- [ ] Book the ferry\r\n    Compare departure times\r\n    Bring ID\r\n\r\n~~~markdown\r\n- [ ] Example only\r\n~~~\r\n\r\n* [X] Check weather"
        try Data(original.utf8).write(to: url)
        let store = try EntryStore(folder: folder)
        XCTAssertEqual(store.entries(in: .tasks).map(\.text), ["Book the ferry\nCompare departure times\nBring ID", "Check weather"])
        XCTAssertEqual(store.entries(in: .tasks).map(\.completed), [false, true])
        XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8))

        try store.add("Buy snacks\n\n  Pack water", in: .tasks)
        let expected = original.replacingOccurrences(of: "- [ ] Book the ferry", with:
            "- [ ] Buy snacks\r\n    \r\n      Pack water\r\n- [ ] Book the ferry")
        XCTAssertEqual(try Data(contentsOf: url), Data(expected.utf8))

        let reopened = try EntryStore(folder: folder)
        XCTAssertEqual(reopened.entries(in: .tasks).map(\.text),
                       ["Buy snacks\n\n  Pack water", "Book the ferry\nCompare departure times\nBring ID", "Check weather"])
    }

    func testDumpOrderingAndCaptureTimesSurviveReopenAndUndo() throws {
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("dump.md")
        try "- Hand-written thought\n  Keep this detail\n".write(to: url, atomically: true, encoding: .utf8)
        let store = try EntryStore(folder: folder)
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        try store.add("Captured thought\nLine one\nLine two", in: .dump, now: instant)
        try store.add("Another thought", in: .dump, now: instant.addingTimeInterval(2))
        let captured = try XCTUnwrap(store.entries(in: .dump).first { $0.title == "Captured thought" })
        try store.move(captured.id, by: 1, in: .dump)

        let reopened = try EntryStore(folder: folder)
        XCTAssertEqual(reopened.entries(in: .dump).map(\.title), ["Another thought", "Hand-written thought", "Captured thought"])
        XCTAssertEqual(reopened.entries(in: .dump).map(\.captured),
                       [Entry.timestamp(instant.addingTimeInterval(2)), nil, Entry.timestamp(instant)])
        let reloaded = try XCTUnwrap(reopened.entries(in: .dump).last)
        let position = try XCTUnwrap(reopened.transition(reloaded.id, in: .dump))
        XCTAssertEqual(reopened.entries(in: .tasks).first?.text, captured.text)
        XCTAssertEqual(reopened.entries(in: .dump).count, 2)
        try reopened.restore(position, removing: reloaded.id)
        XCTAssertEqual(reopened.entries(in: .dump).last?.captured, Entry.timestamp(instant))
        XCTAssertEqual(reopened.entries(in: .dump).last?.text, captured.text)
        XCTAssertTrue(reopened.entries(in: .tasks).isEmpty)
    }

    func testIndependentEditsMergeAndTitleConflictStaysBelowDiskVersion() throws {
        let folder = try temporaryFolder()
        let tasks = folder.appendingPathComponent("tasks.md")
        let dump = folder.appendingPathComponent("dump.md")
        try "- [ ] Ferry\n    Bring ID\n    9:00 AM\n- [ ] Pack\n".write(to: tasks, atomically: true, encoding: .utf8)
        let store = try EntryStore(folder: folder)
        let initial = try XCTUnwrap(store.entries(in: .tasks).first)

        try "- [ ] Ferry\n    Bring passport\n    9:00 AM\n- [ ] Pack outside\n- [ ] Buy water\n"
            .write(to: tasks, atomically: true, encoding: .utf8)
        try "- From another editor\n".write(to: dump, atomically: true, encoding: .utf8)
        let merged = try store.edit(initial, text: "Book ferry\nBring ID\n10:00 AM", in: .tasks)
        XCTAssertEqual(merged.text, "Book ferry\nBring passport\n10:00 AM")
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["Book ferry", "Pack outside", "Buy water"])
        XCTAssertEqual(store.entries(in: .dump).map(\.title), ["From another editor"])

        try "- [ ] Reserve ferry online\n    Bring passport\n    10:00 AM\n- [ ] Pack outside\n- [ ] Buy water\n"
            .write(to: tasks, atomically: true, encoding: .utf8)
        let copy = try store.edit(merged, text: "Call ferry office\nBring passport\n10:00 AM", in: .tasks)
        XCTAssertTrue(copy.conflict)
        XCTAssertTrue(try String(contentsOf: tasks, encoding: .utf8).contains("- [ ] **Conflict copy** — Call ferry office"))
        XCTAssertEqual(try EntryStore(folder: folder).entries(in: .tasks).map(\.title),
                       ["Reserve ferry online", "Call ferry office", "Pack outside", "Buy water"])
    }

    func testExternalReplacementWhileIdleAndEmptySavedTitle() throws {
        let folder = try temporaryFolder()
        let store = try EntryStore(folder: folder)
        try store.add("Before", in: .tasks)
        let initial = try XCTUnwrap(store.entries(in: .tasks).first)
        let tasks = folder.appendingPathComponent("tasks.md")
        try "- [ ] Outside\n".write(to: tasks, atomically: true, encoding: .utf8)
        XCTAssertTrue(try store.refresh())
        XCTAssertFalse(try store.refresh())
        let replacement = try XCTUnwrap(store.entries(in: .tasks).first)
        XCTAssertEqual(replacement.id, initial.id)
        _ = try store.edit(replacement, text: "", in: .tasks)
        XCTAssertEqual(try EntryStore(folder: folder).entries(in: .tasks).map(\.text), [""])
    }

    func testCaptureDateLabelsFollowLocalCalendarDays() throws {
        let iso = ISO8601DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Tallinn"))
        let locale = Locale(identifier: "en_US")
        let now = try XCTUnwrap(iso.date(from: "2026-11-20T00:01:00+02:00"))

        for (timestamp, expected) in [
            ("2026-11-19 22:00:00 +0000", "Today"),
            ("2026-11-19 23:59:00 +0200", "Yesterday"),
            ("2026-11-18 23:59:00 +0200", "2 days ago"),
            ("2026-11-14 00:00:00 +0200", "6 days ago"),
            ("2026-11-13 23:59:00 +0200", "Nov 13, 2026")
        ] {
            let entry = Entry(text: "Example", captured: timestamp)
            let date = try XCTUnwrap(entry.captureDate)
            XCTAssertEqual(CaptureDateLabel.text(for: date, now: now, calendar: calendar, locale: locale), expected)
        }
        XCTAssertNil(Entry(text: "Hand-written").captureDate)
    }

    func testCompletionTimestampsSurviveReorderAndReopen() throws {
        let folder = try temporaryFolder()
        let store = try EntryStore(folder: folder)
        try store.add("First\nDetails", in: .tasks)
        try store.add("Second", in: .tasks)
        let first = try XCTUnwrap(store.entries(in: .tasks).first { $0.title == "First" })
        let second = try XCTUnwrap(store.entries(in: .tasks).first { $0.title == "Second" })
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try store.transition(first.id, in: .tasks, now: now)
        _ = try store.transition(second.id, in: .tasks, now: now.addingTimeInterval(2))
        try store.move(second.id, by: 1, in: .tasks)

        let reopened = try EntryStore(folder: folder)
        let completed = reopened.entries(in: .tasks)
        XCTAssertEqual(completed.map(\.text), ["First\nDetails", "Second"])
        XCTAssertTrue(completed.allSatisfy { $0.completed && $0.completedAt != nil })
        let latest = completed.max { ($0.completedAt ?? "") < ($1.completedAt ?? "") }
        XCTAssertEqual(latest?.id, completed.last?.id)
    }

    func testDraftsPersistSeparatelyAcrossDefaultsInstances() throws {
        let suite = "local.fasttask.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = Drafts(defaults: defaults)
        drafts[.tasks] = "An unfinished task"
        drafts[.dump] = "An unfinished thought\nContinuation"
        XCTAssertTrue(defaults.synchronize())
        let reopened = Drafts(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reopened[.tasks], "An unfinished task")
        XCTAssertEqual(reopened[.dump], "An unfinished thought\nContinuation")
    }

    @MainActor
    func testPanelBackdropUsesOpaqueThemeColorsAndClearCorners() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 80, height: 60)
        let backdrop = OverlayBackdrop(frame: frame)

        for appearanceName in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            backdrop.appearance = appearance
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            appearance.performAsCurrentDrawingAppearance { backdrop.draw(frame) }
            NSGraphicsContext.restoreGraphicsState()

            for (x, y) in [(0, 0), (79, 0), (0, 59), (79, 59)] {
                XCTAssertEqual(bitmap.colorAt(x: x, y: y)?.alphaComponent, 0)
            }
            let center = try XCTUnwrap(bitmap.colorAt(x: 40, y: 30))
            XCTAssertEqual(center.alphaComponent, 1)
            if appearanceName == .darkAqua {
                XCTAssertLessThan(center.redComponent, 0.2)
            } else {
                XCTAssertGreaterThan(center.redComponent, 0.9)
            }
        }
    }

    @MainActor
    func testAppKitKeyboardWorkflow() async throws {
        _ = NSApplication.shared
        let folder = try temporaryFolder()
        let store = try EntryStore(folder: folder)
        try store.add("Second", in: .tasks)
        try store.add("First", in: .tasks)
        try store.add("Saved thought\nDetails", in: .dump)
        let suite = "local.fasttask.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = Drafts(defaults: defaults)
        let overlay = Overlay(store: store, drafts: drafts)
        defer { overlay.hide() }

        func editor() throws -> BlockEditor { try XCTUnwrap(overlay.panel.firstResponder as? BlockEditor) }
        func findView(in view: NSView, matching matches: (NSView) -> Bool) -> NSView? {
            if matches(view) { return view }
            for subview in view.subviews {
                if let match = findView(in: subview, matching: matches) { return match }
            }
            return nil
        }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], characters: String = "",
                 repeating: Bool = false) throws {
            let keyCharacters = [125: "\u{F701}", 126: "\u{F700}"][Int(code)] ?? characters
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: overlay.panel.windowNumber, context: nil,
                characters: keyCharacters, charactersIgnoringModifiers: keyCharacters, isARepeat: repeating, keyCode: code
            ))
            overlay.panel.sendEvent(event)
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        func input(_ text: String) throws {
            try editor().insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }

        overlay.show(on: NSScreen.main)
        let content = try XCTUnwrap(overlay.panel.contentView)
        let status = try XCTUnwrap(findView(in: content) { $0.identifier?.rawValue == "saveStatus" })
        let deletePrompt = try XCTUnwrap(findView(in: content) { $0.identifier?.rawValue == "deletePrompt" })
        XCTAssertTrue(status.isHidden)
        XCTAssertEqual(try editor().address, BlockAddress(pane: .dump))
        try input("Quick note")
        try key(36, .shift, characters: "\r")
        try key(126)
        XCTAssertEqual(try editor().address, BlockAddress(pane: .dump))
        XCTAssertEqual(try editor().selectedRange().location, 0)
        try key(125)
        XCTAssertEqual(try editor().selectedRange().location, "Quick note\n".utf16.count)
        try input("Description")
        try key(126)
        XCTAssertLessThan(try editor().selectedRange().location, "Quick note\n".utf16.count)
        try key(125)
        XCTAssertGreaterThanOrEqual(try editor().selectedRange().location, "Quick note\n".utf16.count)
        try key(125)
        XCTAssertEqual(try editor().string, "Saved thought\nDetails")
        XCTAssertLessThan(try editor().selectedRange().location, "Saved thought\n".utf16.count)
        try key(126)
        XCTAssertEqual(try editor().address, BlockAddress(pane: .dump))
        XCTAssertGreaterThanOrEqual(try editor().selectedRange().location, "Quick note\n".utf16.count)
        try key(36, [], characters: "\r")
        XCTAssertTrue(overlay.panel.isVisible)
        XCTAssertFalse(status.isHidden)
        let saved = try XCTUnwrap(store.entries(in: .dump).first)
        XCTAssertEqual(saved.text, "Quick note\nDescription")
        let savedRow = try XCTUnwrap(findView(in: content) { ($0 as? BlockRow)?.editor.address.id == saved.id })
        let border = try XCTUnwrap(savedRow.layer?.sublayers?.first { $0.animation(forKey: "saveBorderPulse") != nil })
        XCTAssertFalse(savedRow.visibleRect.isEmpty)
        XCTAssertEqual(border.borderWidth, 1)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertFalse(overlay.panel.isVisible)
        XCTAssertNil(border.superlayer)
        overlay.show(on: NSScreen.main)
        XCTAssertTrue(status.isHidden)
        XCTAssertEqual(try editor().string, "")
        try key(36)
        XCTAssertFalse(overlay.panel.isVisible)
        XCTAssertTrue(status.isHidden)
        XCTAssertEqual(store.entries(in: .dump).count, 2)

        overlay.show(on: NSScreen.main)
        try input("Unsaved thought")
        try key(18, .command)
        try input("Unsaved task")
        try key(19, .command)
        XCTAssertEqual(try editor().string, "Unsaved thought")
        try key(35, .command)
        XCTAssertTrue(overlay.pinned)
        try key(53)
        XCTAssertFalse(overlay.pinned)
        overlay.show(on: NSScreen.main)
        XCTAssertEqual(try editor().string, "Unsaved thought")
        XCTAssertEqual(drafts[.tasks], "Unsaved task")

        try key(35, .command)
        try key(36)
        XCTAssertTrue(overlay.panel.isVisible)
        XCTAssertFalse(status.isHidden)
        XCTAssertEqual(try editor().address, BlockAddress(pane: .dump))
        XCTAssertEqual(try editor().string, "")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(status.isHidden)
        XCTAssertTrue(overlay.panel.isVisible)
        try key(125, .option)
        XCTAssertEqual(try editor().address, BlockAddress(pane: .dump))
        try key(125)
        XCTAssertEqual(try editor().string, "Unsaved thought")
        try editor().setSelectedRange(NSRange(location: 3, length: 0))
        try key(125, .option)
        XCTAssertEqual(store.entries(in: .dump).map(\.title), ["Quick note", "Unsaved thought", "Saved thought"])
        XCTAssertEqual(try editor().selectedRange().location, 3)
        try key(125, .option)
        XCTAssertEqual(store.entries(in: .dump).map(\.title), ["Quick note", "Saved thought", "Unsaved thought"])
        try key(126, .option)
        XCTAssertEqual(store.entries(in: .dump).map(\.title), ["Quick note", "Unsaved thought", "Saved thought"])
        XCTAssertEqual(try editor().selectedRange().location, 3)
        try key(125, .option)
        try key(126)
        XCTAssertEqual(try editor().string, "Saved thought\nDetails")
        XCTAssertGreaterThanOrEqual(try editor().selectedRange().location, "Saved thought\n".utf16.count)
        try key(126)
        XCTAssertEqual(try editor().string, "Saved thought\nDetails")
        XCTAssertLessThan(try editor().selectedRange().location, "Saved thought\n".utf16.count)
        try editor().setSelectedRange(NSRange(location: 2, length: 0))
        try key(126)
        XCTAssertEqual(try editor().string, "Quick note\nDescription")
        try key(125)
        XCTAssertEqual(try editor().string, "Saved thought\nDetails")
        try key(36, .command)
        XCTAssertEqual(store.entries(in: .tasks).first?.text, "Saved thought\nDetails")
        try key(6, .command)
        XCTAssertEqual(store.entries(in: .dump).map(\.title), ["Quick note", "Saved thought", "Unsaved thought"])

        try key(18, .command)
        try key(125)
        XCTAssertEqual(try editor().string, "First")
        try key(36, .command)
        XCTAssertEqual(try editor().string, "Second")
        XCTAssertTrue(store.entries(in: .tasks).last?.completed == true)
        try key(125)
        XCTAssertEqual(try editor().string, "Second")
        try key(6, .command)
        XCTAssertEqual(try editor().string, "First")
        try key(36, .command)
        try key(18, [.command, .shift])
        XCTAssertEqual(try editor().string, "First")
        try key(126)
        XCTAssertEqual(try editor().string, "Second")
        try key(125)
        XCTAssertEqual(try editor().string, "First")
        try key(36, .command)
        XCTAssertEqual(try editor().string, "First")
        XCTAssertEqual(store.entries(in: .tasks).map(\.completed), [false, false])
        try key(6, .command)
        XCTAssertEqual(store.entries(in: .tasks).map(\.completed), [false, true])
        try key(36, .command)

        let first = try editor()
        first.setSelectedRange(NSRange(location: 0, length: 5))
        try key(51, [], characters: "\u{7f}")
        XCTAssertEqual(store.entries(in: .tasks).first?.text, "")
        try key(6, .command)
        XCTAssertEqual(store.entries(in: .tasks).first?.text, "First")
        try input(" edited")
        XCTAssertTrue(store.entries(in: .tasks).first?.text.contains(" edited") == true)
        try key(6, .command)
        XCTAssertEqual(store.entries(in: .tasks).first?.text, "First")
        try key(51, [.command, .shift], characters: "\u{7f}")
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["Second"])
        XCTAssertEqual(try editor().string, "Second")
        try key(6, .command)
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["First", "Second"])
        XCTAssertEqual(try editor().string, "First")

        try key(51, .command, characters: "\u{7f}")
        XCTAssertFalse(deletePrompt.isHidden)
        try key(51, .command, characters: "\u{7f}", repeating: true)
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["First", "Second"])
        overlay.poll()
        XCTAssertFalse(deletePrompt.isHidden)
        try key(125, [.command, .option])
        XCTAssertTrue(deletePrompt.isHidden)
        XCTAssertEqual(try editor().string, "Second")
        try key(51, .command, characters: "\u{7f}")
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["First", "Second"])
        try key(126, [.command, .option])
        try key(51, .command, characters: "\u{7f}")
        XCTAssertFalse(deletePrompt.isHidden)
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["First", "Second"])
        try key(51, .command, characters: "\u{7f}")
        XCTAssertTrue(deletePrompt.isHidden)
        XCTAssertEqual(try EntryStore(folder: folder).entries(in: .tasks).map(\.title), ["Second"])
        XCTAssertEqual(try editor().string, "Second")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let neighbor = try editor()
            let neighborRow = findView(in: content) { ($0 as? BlockRow)?.editor === neighbor }
            XCTAssertNotNil(neighborRow?.layer?.animation(forKey: "closeDeletionGap"))
        }
        try key(51, .command, characters: "\u{7f}", repeating: true)
        XCTAssertTrue(deletePrompt.isHidden)
        try key(6, .command)
        XCTAssertEqual(store.entries(in: .tasks).map(\.title), ["First", "Second"])
        XCTAssertEqual(try editor().string, "First")

        try key(19, .command)
        try key(53)
        let dump = folder.appendingPathComponent("dump.md")
        try "- Added while hidden\n".write(to: dump, atomically: true, encoding: .utf8)
        overlay.poll()
        overlay.show(on: NSScreen.main)
        let wrapped = String(repeating: "Wrapped text ", count: 16)
        try input(wrapped)
        try editor().setSelectedRange(NSRange(location: 0, length: 0))
        try key(125)
        XCTAssertEqual(try editor().address, BlockAddress(pane: .dump))
        XCTAssertGreaterThan(try editor().selectedRange().location, 0)
        try key(126)
        XCTAssertEqual(try editor().selectedRange().location, 0)
        try editor().setSelectedRange(NSRange(location: wrapped.utf16.count, length: 0))
        try key(125)
        XCTAssertEqual(try editor().string, "Added while hidden")
        try key(125, [.command, .option])
        XCTAssertEqual(try editor().string, "Added while hidden")
    }
}
