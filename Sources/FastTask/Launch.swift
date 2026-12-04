import AppKit

@main
enum Launch {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = FastTaskApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
