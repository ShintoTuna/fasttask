import AppKit
import ServiceManagement

@MainActor
final class FastTaskApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let shortcut = GlobalShortcut()
    private let preferences = UserDefaults.standard
    private var overlay: Overlay?
    private var pollTimer: Timer?
    private var openingSettings = false
    private var storageError: Error?
    private let shortcutItem = NSMenuItem(title: "Configure Shortcut…", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: nil, keyEquivalent: "")

    private var folder: URL {
        if let path = preferences.string(forKey: "storageFolder"), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/FastTask", isDirectory: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "FastTask")
        statusItem.button?.toolTip = "FastTask"
        let menu = NSMenu()
        menu.delegate = self
        add("Show Overlay", action: #selector(showOverlay), to: menu)
        shortcutItem.target = self
        shortcutItem.action = #selector(configureShortcut)
        menu.addItem(shortcutItem)
        menu.addItem(.separator())
        add("Open Folder in Finder", action: #selector(openFolder), to: menu)
        add("Choose Folder…", action: #selector(chooseFolder), to: menu)
        loginItem.target = self
        loginItem.action = #selector(toggleLogin)
        menu.addItem(loginItem)
        menu.addItem(.separator())
        add("Quit FastTask", action: #selector(quit), to: menu)
        statusItem.menu = menu

        prepareStore()
        shortcut.pressed = { [weak self] in
            guard let self, !openingSettings else { return }
            if let overlay {
                overlay.toggle(on: Overlay.focusedScreen())
            } else {
                showOverlay()
            }
        }
        let configured = preferences.data(forKey: "globalShortcut")
            .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
        if !shortcut.set(configured ?? .standard), configured != nil { shortcut.set(.standard) }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.overlay?.poll() }
        }
    }

    private func add(_ title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.items.first?.title = overlay?.panel.isVisible == true ? "Hide Overlay" : "Show Overlay"
        shortcutItem.title = shortcut.current.map { "Configure Shortcut…  (\($0.label))" }
            ?? "Configure Shortcut…  (unavailable)"
        let login = SMAppService.mainApp.status
        loginItem.state = login == .enabled ? .on : (login == .requiresApproval ? .mixed : .off)
    }

    private func prepareStore() {
        do {
            let store = try EntryStore(folder: folder)
            overlay = Overlay(store: store, drafts: Drafts(defaults: preferences))
            storageError = nil
        } catch {
            storageError = error
        }
    }

    @objc private func showOverlay() {
        if overlay == nil { prepareStore() }
        if let overlay {
            overlay.toggle(on: Overlay.focusedScreen())
        } else if let storageError {
            showError("FastTask couldn’t open its Markdown folder", storageError.localizedDescription)
        }
    }

    @objc private func openFolder() {
        if overlay == nil { prepareStore() }
        if let overlay {
            NSWorkspace.shared.open(overlay.store.folder)
        } else if let storageError {
            showError("FastTask couldn’t open its Markdown folder", storageError.localizedDescription)
        }
    }

    @objc private func chooseFolder() {
        openingSettings = true
        defer { openingSettings = false }
        overlay?.hide()
        let chooser = NSOpenPanel()
        chooser.title = "Choose FastTask Folder"
        chooser.prompt = "Use Folder"
        chooser.canChooseFiles = false
        chooser.canChooseDirectories = true
        chooser.canCreateDirectories = true
        chooser.directoryURL = overlay?.store.folder ?? folder
        NSApp.activate(ignoringOtherApps: true)
        guard chooser.runModal() == .OK, let url = chooser.url else { return }
        do {
            let store = try EntryStore(folder: url)
            if let overlay {
                guard overlay.switchStore(to: store) else {
                    showError("FastTask couldn’t switch folders", "An edit in the current folder still needs to be saved.")
                    return
                }
            } else {
                overlay = Overlay(store: store, drafts: Drafts(defaults: preferences))
            }
            preferences.set(url.path, forKey: "storageFolder")
            storageError = nil
        } catch {
            showError("FastTask couldn’t use this folder", error.localizedDescription)
        }
    }

    @objc private func configureShortcut() {
        openingSettings = true
        defer { openingSettings = false }
        overlay?.hide()
        let recorder = ShortcutRecorder(shortcut.current ?? .standard)
        let alert = NSAlert()
        alert.messageText = "Global Shortcut"
        alert.informativeText = "Press a shortcut using Control, Option, or Command."
        alert.accessoryView = recorder
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Restore Default")
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window == alert.window, recorder.record(event) else { return event }
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
        guard response == .alertFirstButtonReturn || response == .alertThirdButtonReturn else { return }
        let next = response == .alertThirdButtonReturn ? .standard : recorder.shortcut
        if shortcut.set(next) {
            preferences.set(try? JSONEncoder().encode(next), forKey: "globalShortcut")
        } else {
            showError("Shortcut unavailable", "\(next.label) could not be registered. Choose another combination.")
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            showError("FastTask couldn’t change Launch at Login", error.localizedDescription)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard overlay?.prepareToQuit() != false else {
            showError("FastTask has an unsaved edit", "Make the Markdown folder writable again, then try quitting.")
            return .terminateCancel
        }
        return .terminateNow
    }

    private func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
