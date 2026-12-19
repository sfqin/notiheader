import AppKit
import NotiCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var menuBar: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        TrustedUpdater.shared.start()
        appState = AppState()
        menuBar = MenuBarController(appState: appState)
        appState.start()
        _ = AXSidebarNavigator.statusSnapshot()
        Log.info("NotiHeader.app started")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            menuBar?.openStats()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        TrustedUpdater.shared.stop()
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
