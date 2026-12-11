import SwiftUI
import ServiceManagement

// Debug builds enter through DebugEntry (Debug/ScreenshotMode.swift), which hands over
// to this App unless the offscreen screenshot mode was asked for.
#if !DEBUG
@main
#endif
struct SidebarFavoritesManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var configManager = ConfigManager.shared
    @StateObject private var coordinator = FavoriteSyncCoordinator.shared
    @State private var showingAddSheet = false

    init() {
        // Warm the menu bar icon store so custom icons are ready before the menu first opens.
        _ = MenuBarIconStore.shared
    }

    var body: some Scene {
        Window("Sidebar Favorites", id: "main") {
            ContentView(showingAddSheet: $showingAddSheet)
                .environmentObject(configManager)
                .environmentObject(coordinator)
        }
        .windowStyle(.hiddenTitleBar)
        // `.contentSize` pinned the window to its content, so a list longer than
        // the window could only be scrolled, never given more room.
        .windowResizability(.contentMinSize)
        .defaultSize(width: 400, height: 560)
        .commands {
            AppCommands(showingAddSheet: $showingAddSheet)
        }

        // The favorite editor. A window rather than a sheet so it can be moved
        // and resized, and so it does not cover the list it is describing.
        // One window per value: re-editing the same favorite focuses the window
        // already showing it.
        WindowGroup(id: "editor", for: String.self) { $token in
            FavoriteEditorWindow(token: token ?? FavoriteEditorWindow.newFavoriteToken)
                .environmentObject(configManager)
                .environmentObject(coordinator)
        }
        .defaultSize(width: 480, height: 720)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
                .environmentObject(configManager)
        }

        // Menu bar icon - always visible, controlled by isInserted
        MenuBarExtra("SidebarFavorites", systemImage: "sidebar.left", isInserted: .constant(configManager.config.settings.showInMenuBar)) {
            MenuBarView()
                .environmentObject(configManager)
                .environmentObject(coordinator)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Menu commands that need access to app-level state, kept separate from the App's
/// scene body so `Cmd-N` reaches the same `showingAddSheet` binding `ContentView` reads.
struct AppCommands: Commands {
    @Binding var showingAddSheet: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Favorite...") {
                // The editor is its own window now, so this no longer depends on
                // the main window being open.
                openWindow(id: "editor", value: FavoriteEditorWindow.newFavoriteToken)
            }
            .keyboardShortcut("n", modifiers: .command)
        }
    }
}

/// Manages background-only startup and Dock icon visibility when
/// `settings.launchInBackground` is enabled.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowCloseObserver: NSObjectProtocol?
    private let optionHeldAtLaunch = NSEvent.modifierFlags.contains(.option)

    private var backgroundModeEnabled: Bool {
        let settings = ConfigManager.shared.config.settings
        return settings.launchInBackground && settings.showInMenuBar
    }

    private var shouldHideAtLaunch: Bool {
        backgroundModeEnabled && !optionHeldAtLaunch
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if shouldHideAtLaunch {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            await FavoriteSyncCoordinator.shared.bootstrap()
            if FavoriteSyncCoordinator.shared.isShowingMigrationConsent {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        if shouldHideAtLaunch {
            closeMainWindow()
            // SwiftUI may create the initial window on the next main-loop turn.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.shouldHideAtLaunch,
                      !FavoriteSyncCoordinator.shared.isShowingMigrationConsent else { return }
                self.closeMainWindow()
            }
        }

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let closingWindow = notification.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, self.backgroundModeEnabled else { return }
                let hasOtherVisibleWindows = NSApp.windows.contains {
                    $0 !== closingWindow && $0.isVisible && $0.level == .normal
                }
                if !hasOtherVisibleWindows {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    private func closeMainWindow() {
        for window in NSApp.windows where window.level == .normal {
            window.close()
        }
    }
}
