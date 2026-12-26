import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var configManager: ConfigManager
    @EnvironmentObject var coordinator: FavoriteSyncCoordinator
    @ObservedObject private var iconStore = MenuBarIconStore.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Show favorites
        if !coordinator.sidebarRows.isEmpty {
            sidebarRowsMenu
        } else if configManager.config.favorites.isEmpty {
            Text("No Favorites")
                .foregroundColor(.secondary)
        } else {
            let items = orderedFavorites
            let nameCounts = Dictionary(
                items.filter { !$0.isSpacer }.map { ($0.name, 1) },
                uniquingKeysWith: +
            )
            ForEach(items) { favorite in
                // A spacer separates the sidebar, so it separates the menu too.
                if favorite.isSpacer {
                    Divider()
                } else {
                    let title = (nameCounts[favorite.name, default: 0] > 1)
                        ? "\(favorite.name) (\(disambiguator(for: favorite.expandedFolderPath)))"
                        : favorite.name
                    Button(action: {
                        coordinator.revealInFinder(favorite.folderPath)
                    }) {
                        Label {
                            Text(title)
                        } icon: {
                            if let image = iconStore.icons[favorite.id] {
                                Image(nsImage: image)
                                    .renderingMode(.template)
                            } else {
                                Image(systemName: favorite.iconType == .sfSymbol ? favorite.iconValue : "folder")
                            }
                        }
                    }
                }
            }
        }

        Divider()

        Button("Open SidebarFavorites...") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        .keyboardShortcut("o", modifiers: .command)

        Button("Refresh All") {
            Task { await coordinator.syncAll(force: true) }
        }

        if #available(macOS 14.0, *) {
            SettingsLink {
                Text("Preferences...")
            }
            .keyboardShortcut(",", modifiers: .command)
        } else {
            Button("Preferences...") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        Divider()

        // Same build string the main window's footer shows, so the version is
        // readable without opening anything.
        Text("SidebarFavorites \(AppVersion.display)")

        Button("Quit SidebarFavorites") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    private var orderedFavorites: [Favorite] {
        let byID = Dictionary(
            configManager.config.favorites.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [Favorite] = []
        var seen: Set<UUID> = []

        for slot in configManager.config.sidebarOrder {
            guard case .favorite(let id) = slot,
                  let favorite = byID[id],
                  seen.insert(id).inserted else {
                continue
            }
            result.append(favorite)
        }

        for favorite in configManager.config.favorites where seen.insert(favorite.id).inserted {
            result.append(favorite)
        }
        return result
    }

    private func disambiguator(for expandedPath: String) -> String {
        let home = NSHomeDirectory()
        if expandedPath == home || expandedPath.hasPrefix(home + "/") {
            return "~"
        }
        if expandedPath.hasPrefix("/Volumes/") {
            let rest = expandedPath.dropFirst("/Volumes/".count)
            if let volumeName = rest.split(separator: "/").first, !volumeName.isEmpty {
                return String(volumeName)
            }
        }
        return URL(fileURLWithPath: expandedPath).deletingLastPathComponent().lastPathComponent
    }

    @ViewBuilder
    private var sidebarRowsMenu: some View {
        let rows = coordinator.sidebarRows
        let favoritesByID = Dictionary(
            configManager.config.favorites.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let favoriteByItemID: [UInt32: Favorite] = coordinator.boundItems.reduce(into: [:]) { acc, pair in
            guard pair.value != SidebarReconciler.locationsRowSentinel,
                  let fav = favoritesByID[pair.key],
                  !fav.locationsOnly else {
                return
            }
            acc[pair.value] = fav
        }
        let shownFavoriteIDs = Set(rows.compactMap { favoriteByItemID[$0.itemID]?.id })
        let missingFavorites = orderedFavorites.filter { favorite in
            guard !favorite.isSpacer, !shownFavoriteIDs.contains(favorite.id) else {
                return false
            }
            return !rows.contains { $0.matches(anyOf: favorite.pathMatchCandidates) }
        }

        let liveNames = rows.compactMap { row -> String? in
            if favoriteByItemID[row.itemID]?.isSpacer == true { return nil }
            return row.displayName
        }
        let allNames = liveNames + missingFavorites.map(\.name)
        let nameCounts = Dictionary(allNames.map { ($0, 1) }, uniquingKeysWith: +)

        ForEach(rows, id: \.itemID) { row in
            let matched = favoriteByItemID[row.itemID]
            if matched?.isSpacer == true {
                Divider()
            } else {
                let targetPath = matched?.folderPath ?? row.location
                let displayName = row.displayName
                let title = (nameCounts[displayName, default: 0] > 1 && row.location != nil)
                    ? "\(displayName) (\(disambiguator(for: row.location!)))"
                    : displayName

                Button(action: {
                    if let targetPath {
                        coordinator.revealInFinder(targetPath)
                    }
                }) {
                    Label {
                        Text(title)
                    } icon: {
                        if let matched, let image = iconStore.icons[matched.id] {
                            Image(nsImage: image)
                                .renderingMode(.template)
                        } else if let matched {
                            Image(systemName: matched.iconType == .sfSymbol ? matched.iconValue : "folder")
                        } else {
                            Image(systemName: systemIconName(for: row.location))
                        }
                    }
                }
                .disabled(targetPath == nil)
            }
        }

        // Retain configured favorites absent from Finder's Favorites snapshot
        // (such as Locations-only disks or currently unmounted shares).
        ForEach(missingFavorites) { favorite in
            let title = (nameCounts[favorite.name, default: 0] > 1)
                ? "\(favorite.name) (\(disambiguator(for: favorite.expandedFolderPath)))"
                : favorite.name
            Button(action: {
                coordinator.revealInFinder(favorite.folderPath)
            }) {
                Label {
                    Text(title)
                } icon: {
                    if let image = iconStore.icons[favorite.id] {
                        Image(nsImage: image)
                            .renderingMode(.template)
                    } else {
                        Image(systemName: favorite.iconType == .sfSymbol ? favorite.iconValue : "folder")
                    }
                }
            }
        }
    }

    private func systemIconName(for path: String?) -> String {
        guard let path else { return "folder" }
        let home = NSHomeDirectory()
        switch path {
        case home: return "house"
        case "\(home)/Desktop": return "menubar.dock.rectangle"
        case "\(home)/Documents": return "document"
        case "\(home)/Downloads": return "arrow.down.circle"
        case "\(home)/Pictures": return "photo"
        case "\(home)/Movies": return "movieclapper"
        case "\(home)/Music": return "music.note"
        case "/Applications": return "app.badge"
        default: return "folder"
        }
    }
}

#Preview {
    MenuBarView()
        .environmentObject(ConfigManager.shared)
        .environmentObject(FavoriteSyncCoordinator.shared)
}
