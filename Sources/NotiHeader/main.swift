import AppKit
import NotiCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var menuBar: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState = AppState()
        menuBar = MenuBarController(appState: appState)
        appState.start()
        Log.info("NotiHeader.app started")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            menuBar?.openStats()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.stop()
        Log.info("NotiHeader.app terminated")
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
