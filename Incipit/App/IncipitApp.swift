import SwiftUI
import AppKit

@main
struct IncipitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Incipit", id: "main") {
            MainView(model: delegate.model)
        }
        .defaultSize(width: 900, height: 660)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AppCommands(model: delegate.model) }

        Window("Library", id: LibraryView.windowID) {
            LibraryView(model: delegate.model)
        }
        .defaultSize(width: 720, height: 640)
        .keyboardShortcut("l")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // A test run must not take the keyboard away from whatever the user is doing.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            NSApp.setActivationPolicy(.accessory)
        }
        // Lets screenshots be taken in both appearances without changing the system setting.
        switch ProcessInfo.processInfo.environment["INCIPIT_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}
