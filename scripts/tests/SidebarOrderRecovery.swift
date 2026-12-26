import Foundation

/// In-memory Finder Favorites + Locations backend for regression tests.
/// Tracks read vs. write counts so tests can assert read-only observation never
/// writes back to Finder.
final class FakeSidebarBackend: SidebarBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [SidebarItem]
    private var nextID: UInt32 = 100
    private var locationsIcons: [String: String] = [:]
    private var validVolumePaths: Set<String>
    private(set) var writeCount = 0
    private(set) var snapshotCount = 0

    init(rows: [SidebarItem] = [], validVolumePaths: Set<String> = []) {
        self.rows = rows
        self.validVolumePaths = validVolumePaths
    }

    func resetCounters() {
        lock.lock()
        defer { lock.unlock() }
        writeCount = 0
        snapshotCount = 0
    }

    func setValidVolumePaths(_ paths: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        validVolumePaths = paths
    }

    func currentRows() -> [SidebarItem] {
        lock.lock()
        defer { lock.unlock() }
        return rows
    }

    func locationOSType(for path: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return locationsIcons[path]
    }

    /// Simulate Finder pruning a row (e.g. disconnected SMB share while asleep).
    func simulateFinderPrune(itemID: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        rows.removeAll { $0.itemID == itemID }
    }

    /// Simulate user dragging a row directly in Finder to `newIndex`.
    func simulateFinderDrag(itemID: UInt32, toIndex newIndex: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let oldIndex = rows.firstIndex(where: { $0.itemID == itemID }) else { return }
        let row = rows.remove(at: oldIndex)
        let clamped = max(0, min(newIndex, rows.count))
        rows.insert(row, at: clamped)
    }

    // MARK: - SidebarBackend

    func snapshot() throws -> [SidebarItem] {
        lock.lock()
        defer { lock.unlock() }
        snapshotCount += 1
        return rows
    }

    func item(withID itemID: UInt32) throws -> SidebarItem? {
        lock.lock()
        defer { lock.unlock() }
        return rows.first { $0.itemID == itemID }
    }

    @discardableResult
    func upsert(url: URL, displayName: String, osType: String, expecting itemID: UInt32?) throws -> SidebarItemManager.UpsertResult {
        lock.lock()
        defer { lock.unlock() }
        writeCount += 1

        if let index = rows.firstIndex(where: { $0.matches(anyOf: [url.path]) }) {
            let previous = rows[index]
            if let expected = itemID, previous.itemID != expected {
                throw SidebarItemManager.SidebarError.itemNotFound
            }
            let updated = SidebarItem(
                itemID: previous.itemID,
                displayName: itemID != nil ? previous.displayName : displayName,
                path: url.path,
                osType: osType
            )
            rows[index] = updated
            return SidebarItemManager.UpsertResult(row: updated, preexisting: previous)
        }

        if itemID != nil {
            throw SidebarItemManager.SidebarError.itemNotFound
        }

        let created = SidebarItem(
            itemID: nextID,
            displayName: displayName,
            path: url.path,
            osType: osType
        )
        nextID += 1
        rows.append(created)
        return SidebarItemManager.UpsertResult(row: created, preexisting: nil)
    }

    func setOSType(_ osType: String, itemID: UInt32) throws {
        lock.lock()
        defer { lock.unlock() }
        writeCount += 1
        guard let index = rows.firstIndex(where: { $0.itemID == itemID }) else {
            throw SidebarItemManager.SidebarError.itemNotFound
        }
        let existing = rows[index]
        rows[index] = SidebarItem(
            itemID: existing.itemID,
            displayName: existing.displayName,
            path: existing.path,
            osType: osType,
            recordedPath: existing.recordedPath
        )
    }

    func clearOSType(url: URL, displayName: String) throws {
        lock.lock()
        defer { lock.unlock() }
        writeCount += 1
        guard let index = rows.firstIndex(where: { $0.matches(anyOf: [url.path]) }) else {
            throw SidebarItemManager.SidebarError.itemNotFound
        }
        let existing = rows[index]
        rows[index] = SidebarItem(
            itemID: existing.itemID,
            displayName: displayName,
            path: existing.path,
            osType: nil,
            recordedPath: existing.recordedPath
        )
    }

    @discardableResult
    func setVolumeOSType(_ osType: String?, path: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        writeCount += 1
        guard validVolumePaths.contains(path) else { return false }
        if let osType {
            locationsIcons[path] = osType
        } else {
            locationsIcons.removeValue(forKey: path)
        }
        return true
    }

    func place(url: URL, displayName: String, after anchorID: UInt32?) throws {
        lock.lock()
        defer { lock.unlock() }
        writeCount += 1
        guard let index = rows.firstIndex(where: { $0.matches(anyOf: [url.path]) }) else {
            throw SidebarItemManager.SidebarError.itemNotFound
        }
        let row = rows.remove(at: index)
        if let anchorID {
            guard let anchorIndex = rows.firstIndex(where: { $0.itemID == anchorID }) else {
                rows.insert(row, at: index)
                throw SidebarItemManager.SidebarError.itemNotFound
            }
            rows.insert(row, at: anchorIndex + 1)
        } else {
            rows.insert(row, at: 0)
        }
    }

    func remove(itemID: UInt32) throws {
        lock.lock()
        defer { lock.unlock() }
        writeCount += 1
        guard let index = rows.firstIndex(where: { $0.itemID == itemID }) else {
            throw SidebarItemManager.SidebarError.itemNotFound
        }
        rows.remove(at: index)
    }
}

/// Thread-safe mutable test state shared with `@Sendable` closures.
final class TestProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var reachablePaths: Set<String>
    private var volumeRoots: Set<String>
    private(set) var helperBuildCount = 0
    private(set) var helperTeardownCount = 0
    private(set) var targetExistsCalls: [(path: String, onMainThread: Bool)] = []
    private var favoritesChangedHandler: (@Sendable () -> Void)?

    init(reachablePaths: Set<String> = [], volumeRoots: Set<String> = []) {
        self.reachablePaths = reachablePaths
        self.volumeRoots = volumeRoots
    }

    func setReachable(_ path: String, _ reachable: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if reachable {
            reachablePaths.insert(path)
        } else {
            reachablePaths.remove(path)
        }
    }

    func setVolumeRoot(_ path: String, _ isVolume: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if isVolume {
            volumeRoots.insert(path)
        } else {
            volumeRoots.remove(path)
        }
    }

    func targetExists(_ favorite: Favorite) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let path = favorite.expandedFolderPath
        targetExistsCalls.append((path: path, onMainThread: Thread.isMainThread))
        return reachablePaths.contains(path)
    }

    func isVolumeRoot(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return volumeRoots.contains(path)
    }

    func recordHelperBuild(generation: Int) -> BuildOutcome {
        lock.lock()
        defer { lock.unlock() }
        helperBuildCount += 1
        return BuildOutcome(digest: "test-\(helperBuildCount)", generation: generation, contentChanged: false)
    }

    func recordHelperTeardown() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        helperTeardownCount += 1
        return []
    }

    func resetCounters() {
        lock.lock()
        defer { lock.unlock() }
        helperBuildCount = 0
        helperTeardownCount = 0
        targetExistsCalls.removeAll()
    }

    func setFavoritesChangedHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        favoritesChangedHandler = handler
    }

    func triggerFavoritesChanged() {
        lock.lock()
        let handler = favoritesChangedHandler
        lock.unlock()
        handler?()
    }
}

@main
struct SidebarOrderRecoveryTests {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func makeFavorite(
        name: String,
        path: String,
        osType: String,
        enabled: Bool = true,
        locationsOnly: Bool = false
    ) -> Favorite {
        Favorite(
            id: UUID(),
            name: name,
            folderPath: path,
            iconType: .sfSymbol,
            iconValue: "folder.fill",
            enabled: enabled,
            osType: osType,
            locationsOnly: locationsOnly
        )
    }

    @MainActor
    static func makeHarness(
        workRoot: URL,
        name: String,
        initialRows: [SidebarItem],
        reachablePaths: Set<String>,
        volumeRoots: Set<String> = []
    ) -> (ConfigManager, FavoriteSyncCoordinator, FakeSidebarBackend, TestProbe) {
        let dir = workRoot.appendingPathComponent(name, isDirectory: true)
        let configManager = ConfigManager(appSupportURL: dir)
        let backend = FakeSidebarBackend(rows: initialRows, validVolumePaths: volumeRoots)
        let probe = TestProbe(reachablePaths: reachablePaths, volumeRoots: volumeRoots)

        let env = FavoriteSyncCoordinator.Environment(
            sidebar: backend,
            buildHelper: { _, _, generation, _, _ in
                probe.recordHelperBuild(generation: generation)
            },
            teardownHelper: {
                probe.recordHelperTeardown()
            },
            syncAdvancedHelpers: { _ in [] },
            removeAllAdvancedHelpers: { [] },
            removeAdvancedHelper: { _ in },
            favoritesWithOrphanedHelpers: { _ in [] },
            targetExists: { probe.targetExists($0) },
            isVolumeRoot: { probe.isVolumeRoot($0) },
            reportOwnIcons: { _ in [] },
            coalescingWindowNanoseconds: 0,
            orderCaptureDebounceNanoseconds: 0,
            observeWorkspaceNotifications: false,
            observeFavoritesChanges: { handler in
                probe.setFavoritesChangedHandler(handler)
                return {}
            }
        )

        let coordinator = FavoriteSyncCoordinator(configManager: configManager, environment: env)
        return (configManager, coordinator, backend, probe)
    }

    static func main() async {
        let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        do {
            try await testWakeRestoresPrunedShareOffMainActor(work: work)
            try await testAutoSyncSuspendedAfterRemoveAll(work: work)
            try await testFinderReorderCapturedBeforeDisconnectWithoutRefresh(work: work)
            try await testLocationsOnlyFavorites(work: work)
            print("PASS: wake recovery (stale boundItems + off-main-actor check), Remove All suspension (wake + mount), Finder-side reorder capture without write-back, and Locations-only favorites all passed.")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    // MARK: - Test 1: Wake recovers a share pruned while asleep despite stale boundItems

    @MainActor
    static func testWakeRestoresPrunedShareOffMainActor(work: URL) async throws {
        let sharePath = "/Volumes/NAS/Media"
        let rowA = SidebarItem(itemID: 10, displayName: "Desktop", path: "/Users/test/Desktop", osType: nil)
        let rowB = SidebarItem(itemID: 20, displayName: "Downloads", path: "/Users/test/Downloads", osType: nil)
        let share = makeFavorite(name: "Media", path: sharePath, osType: "S001")

        let (configManager, coordinator, backend, probe) = makeHarness(
            workRoot: work,
            name: "wake-pruned-share",
            initialRows: [rowA, rowB],
            reachablePaths: [sharePath]
        )
        try configManager.addFavorite(share)

        // Initial reconcile adds Media at the bottom, then user moves it between A and B.
        await coordinator.syncAll(force: false)
        guard let initialID = coordinator.boundItems[share.id] else {
            throw Failure("Media was not bound on initial reconcile")
        }
        backend.simulateFinderDrag(itemID: initialID, toIndex: 1)
        await coordinator.captureObservedSidebarOrder()
        try check(
            configManager.config.sidebarOrder == [.unmanaged(10), .favorite(share.id), .unmanaged(20)],
            "expected saved order [A, Media, B], got \(configManager.config.sidebarOrder)"
        )

        // Finder prunes Media while asleep; coordinator.boundItems still holds stale `initialID`.
        backend.simulateFinderPrune(itemID: initialID)
        try check(coordinator.boundItems[share.id] == initialID, "precondition: boundItems should still hold stale ID")

        backend.resetCounters()
        probe.resetCounters()

        // Wake with path reachable and NO mount notification.
        await coordinator.handleSystemWake()

        try check(!probe.targetExistsCalls.isEmpty, "wake did not probe target reachability")
        try check(
            probe.targetExistsCalls.allSatisfy { !$0.onMainThread },
            "wake checked network path reachability on the main thread"
        )
        let restoredRows = backend.currentRows()
        try check(restoredRows.count == 3, "expected 3 rows after wake restore, got \(restoredRows.count)")
        try check(
            restoredRows[0].itemID == 10 && restoredRows[1].path == sharePath && restoredRows[2].itemID == 20,
            "wake did not restore Media between A and B: \(restoredRows.map(\.displayName))"
        )
        try check(
            coordinator.boundItems[share.id] == restoredRows[1].itemID,
            "boundItems was not updated to restored row ID"
        )

        // Second wake while Media IS present should neither probe filesystem nor mutate Finder.
        backend.resetCounters()
        probe.resetCounters()
        await coordinator.handleSystemWake()
        try check(probe.targetExistsCalls.isEmpty, "wake probed filesystem even though all favorites were present")
        try check(backend.writeCount == 0 && probe.helperBuildCount == 0, "wake reconciled needlessly when all rows existed")

        // Prune Media again while NOT reachable -> wake must not reconcile.
        if let liveID = coordinator.boundItems[share.id] {
            backend.simulateFinderPrune(itemID: liveID)
        }
        probe.setReachable(sharePath, false)
        backend.resetCounters()
        probe.resetCounters()
        await coordinator.handleSystemWake()
        try check(backend.writeCount == 0 && probe.helperBuildCount == 0, "wake reconciled while share was unreachable")
    }

    // MARK: - Test 2: Automatic sync stays suspended after Remove All Sidebar Icons

    @MainActor
    static func testAutoSyncSuspendedAfterRemoveAll(work: URL) async throws {
        let localPath = "/Users/test/Projects"
        let sharePath = "/Volumes/NAS/TV"
        let diskPath = "/Volumes/Backup"

        let localFav = makeFavorite(name: "Projects", path: localPath, osType: "S001")
        let shareFav = makeFavorite(name: "TV", path: sharePath, osType: "S002")
        let diskFav = makeFavorite(name: "Backup", path: diskPath, osType: "S003", locationsOnly: true)

        let (configManager, coordinator, backend, probe) = makeHarness(
            workRoot: work,
            name: "suspend-after-remove-all",
            initialRows: [],
            reachablePaths: [localPath, sharePath, diskPath],
            volumeRoots: [diskPath]
        )
        try configManager.addFavorite(localFav)
        try configManager.addFavorite(shareFav)
        try configManager.addFavorite(diskFav)

        await coordinator.syncAll(force: false)
        try check(coordinator.boundItems[localFav.id] != nil, "local favorite was not applied")
        try check(coordinator.boundItems[shareFav.id] != nil, "share favorite was not applied")
        try check(backend.locationOSType(for: diskPath) == "S003", "Locations-only disk was not stamped")

        // Explicit removal clears rows and helper, leaving favorites enabled in config.
        let removeWarnings = await coordinator.removeAllSidebarIcons()
        try check(removeWarnings.isEmpty, "unexpected removeAll warnings: \(removeWarnings)")
        try check(coordinator.autoSyncSuspended, "autoSyncSuspended was not set after removeAllSidebarIcons")
        try check(coordinator.boundItems.isEmpty, "boundItems should be empty after removeAllSidebarIcons")
        try check(coordinator.sidebarRows.isEmpty, "sidebarRows was not refreshed after removeAllSidebarIcons")
        try check(backend.currentRows().isEmpty, "managed rows were not removed")
        try check(backend.locationOSType(for: diskPath) == nil, "Locations icon was not cleared")

        backend.resetCounters()
        probe.resetCounters()

        // Wake with existing local folder must NOT rebuild helper or re-add rows.
        await coordinator.handleSystemWake()
        try check(probe.helperBuildCount == 0 && backend.writeCount == 0, "wake undid Remove All Sidebar Icons")

        // Matching volume mounts (regular share and Locations-only disk) must NOT reapply icons.
        await coordinator.handleVolumeMounted(at: URL(fileURLWithPath: "/Volumes/NAS"))
        await coordinator.handleVolumeMounted(at: URL(fileURLWithPath: diskPath))
        try check(probe.helperBuildCount == 0 && backend.writeCount == 0, "volume mount undid Remove All Sidebar Icons")

        // Disabling a favorite while suspended must NOT reapply the remaining enabled favorites.
        var disabledLocal = configManager.getFavorite(id: localFav.id)!
        disabledLocal.enabled = false
        try configManager.updateFavorite(disabledLocal)
        await coordinator.favoriteToggled(disabledLocal)
        try check(coordinator.autoSyncSuspended, "disabling a favorite while suspended unexpectedly resumed auto-sync")
        try check(probe.helperBuildCount == 0 && backend.writeCount == 0, "disabling a favorite while suspended reapplied icons")

        // Re-enabling localFav (or clicking Refresh) explicitly chooses to reapply icons.
        disabledLocal.enabled = true
        try configManager.updateFavorite(disabledLocal)
        await coordinator.syncAll(force: true)
        try check(!coordinator.autoSyncSuspended, "syncAll did not resume auto-sync")
        try check(coordinator.boundItems[localFav.id] != nil, "local favorite was not reapplied on Refresh")
        try check(coordinator.boundItems[shareFav.id] != nil, "share favorite was not reapplied on Refresh")
        try check(backend.locationOSType(for: diskPath) == "S003", "Locations disk was not reapplied on Refresh")

        // After reapplying, automatic mount recovery works again.
        if let shareID = coordinator.boundItems[shareFav.id] {
            backend.simulateFinderPrune(itemID: shareID)
        }
        await coordinator.handleVolumeMounted(at: URL(fileURLWithPath: "/Volumes/NAS"))
        try check(
            backend.currentRows().contains(where: { $0.path == sharePath }),
            "mount recovery did not resume after explicit Refresh"
        )
    }

    // MARK: - Test 3: Finder-side reorder captured before disconnect without manual Refresh

    @MainActor
    static func testFinderReorderCapturedBeforeDisconnectWithoutRefresh(work: URL) async throws {
        let pathA = "/Users/test/A"
        let pathB = "/Users/test/B"
        let pathShare = "/Volumes/NAS/Share"

        let rowA = SidebarItem(itemID: 10, displayName: "A", path: pathA, osType: nil)
        let rowB = SidebarItem(itemID: 20, displayName: "B", path: pathB, osType: nil)
        let rowShare = SidebarItem(itemID: 30, displayName: "Share", path: pathShare, osType: nil)

        let favB = makeFavorite(name: "B", path: pathB, osType: "S001")
        let favShare = makeFavorite(name: "Share", path: pathShare, osType: "S002")

        let (configManager, coordinator, backend, probe) = makeHarness(
            workRoot: work,
            name: "finder-drag-before-disconnect",
            initialRows: [rowA, rowB, rowShare],
            reachablePaths: [pathB, pathShare]
        )
        try configManager.addFavorite(favB)
        try configManager.addFavorite(favShare)

        await coordinator.syncAll(force: false)
        try check(
            configManager.config.sidebarOrder == [.unmanaged(10), .favorite(favB.id), .favorite(favShare.id)],
            "unexpected initial sidebarOrder: \(configManager.config.sidebarOrder)"
        )

        // User drags Share from below B to above A directly in Finder.
        backend.resetCounters()
        probe.resetCounters()
        backend.simulateFinderDrag(itemID: 30, toIndex: 0)
        probe.triggerFavoritesChanged()
        // Allow MainActor observer task to schedule & run its read-only capture.
        await Task.yield()
        await coordinator.flushPendingOrderCapture()

        try check(backend.writeCount == 0 && probe.helperBuildCount == 0, "observing Finder reorder wrote back to Finder")
        try check(
            configManager.config.sidebarOrder == [.favorite(favShare.id), .unmanaged(10), .favorite(favB.id)],
            "Finder reorder was not saved: \(configManager.config.sidebarOrder)"
        )

        // Share disconnects and Finder prunes row 30 before any manual Refresh.
        probe.setReachable(pathShare, false)
        backend.simulateFinderPrune(itemID: 30)
        probe.triggerFavoritesChanged()
        await Task.yield()
        await coordinator.flushPendingOrderCapture()

        try check(backend.writeCount == 0, "observing Finder prune wrote back to Finder")
        try check(
            configManager.config.sidebarOrder == [.favorite(favShare.id), .unmanaged(10), .favorite(favB.id)],
            "saved order lost Share's new slot after prune: \(configManager.config.sidebarOrder)"
        )

        // Share remounts -> mount notification restores Share ABOVE A without manual Refresh.
        probe.setReachable(pathShare, true)
        await coordinator.handleVolumeMounted(at: URL(fileURLWithPath: "/Volumes/NAS"))

        let finalRows = backend.currentRows()
        try check(finalRows.count == 3, "expected 3 rows after remount, got \(finalRows.count)")
        try check(
            finalRows[0].path == pathShare && finalRows[1].itemID == 10 && finalRows[2].itemID == 20,
            "remounted Share was not placed above A: \(finalRows.map(\.displayName))"
        )
    }

    // MARK: - Test 4: Locations-only favorites

    @MainActor
    static func testLocationsOnlyFavorites(work: URL) async throws {
        let docsPath = "/Users/test/Docs"
        let disk1Path = "/Volumes/ExtDisk1"
        let disk2Path = "/Volumes/ExtDisk2"
        let disk3Path = "/Volumes/ExtDisk3"
        let swapPath = "/Volumes/SwapDisk"

        let rowDocs = SidebarItem(itemID: 10, displayName: "Docs", path: docsPath, osType: nil)
        let favDocs = makeFavorite(name: "Docs", path: docsPath, osType: "S001")
        let favDisk1 = makeFavorite(name: "ExtDisk1", path: disk1Path, osType: "S002", locationsOnly: true)
        let favDisk2 = makeFavorite(name: "ExtDisk2", path: disk2Path, osType: "S003", locationsOnly: true)
        let favDisk3 = makeFavorite(name: "ExtDisk3", path: disk3Path, osType: "S004", locationsOnly: true)
        let favSwap = makeFavorite(name: "SwapDisk", path: swapPath, osType: "S005", locationsOnly: false)

        let (configManager, coordinator, backend, probe) = makeHarness(
            workRoot: work,
            name: "locations-only",
            initialRows: [rowDocs],
            reachablePaths: [docsPath, disk1Path, swapPath],
            volumeRoots: [disk1Path, swapPath]
        )
        try configManager.addFavorite(favDocs)
        try configManager.addFavorite(favDisk1)
        try configManager.addFavorite(favDisk2)
        try configManager.addFavorite(favDisk3)
        try configManager.addFavorite(favSwap)

        await coordinator.syncAll(force: false)

        // Disk1 is bound via locationsRowSentinel, has Locations icon, no Favorites row, not in sidebarOrder.
        try check(
            coordinator.boundItems[favDisk1.id] == SidebarReconciler.locationsRowSentinel,
            "Locations-only disk was not marked bound with sentinel"
        )
        try check(backend.locationOSType(for: disk1Path) == "S002", "Disk1 Locations icon not set")
        try check(!backend.currentRows().contains(where: { $0.path == disk1Path }), "Locations-only disk got a Favorites row")
        try check(
            !configManager.config.sidebarOrder.contains(.favorite(favDisk1.id))
                && !configManager.config.sidebarOrder.contains(.unmanaged(SidebarReconciler.locationsRowSentinel)),
            "Locations-only disk leaked into sidebarOrder: \(configManager.config.sidebarOrder)"
        )

        // Wake while Disk1 is bound and Disk2/Disk3 are still unmounted -> must NOT reconcile.
        backend.resetCounters()
        probe.resetCounters()
        await coordinator.handleSystemWake()
        try check(
            backend.writeCount == 0 && probe.helperBuildCount == 0,
            "wake reconciled needlessly for already-bound Locations-only disk"
        )

        // moveInSidebar on a Locations-only favorite must be a no-op (never passes UInt32.max to Finder).
        await coordinator.moveInSidebar(favDisk1, by: -1)
        try check(backend.writeCount == 0 && coordinator.lastError == nil, "moveInSidebar touched Finder for Locations-only disk")

        // Disk2 mounts -> volume mount notification stamps Disk2 Locations icon.
        probe.setReachable(disk2Path, true)
        probe.setVolumeRoot(disk2Path, true)
        backend.setValidVolumePaths([disk1Path, disk2Path, swapPath])
        await coordinator.handleVolumeMounted(at: URL(fileURLWithPath: disk2Path))
        try check(backend.locationOSType(for: disk2Path) == "S003", "Disk2 Locations icon not applied on mount")
        try check(
            coordinator.boundItems[favDisk2.id] == SidebarReconciler.locationsRowSentinel,
            "Disk2 not bound after mount"
        )
        try check(!configManager.config.sidebarOrder.contains(.favorite(favDisk2.id)), "Disk2 leaked into sidebarOrder")

        // Disk3 becomes reachable by wake (no mount notification) -> wake stamps Disk3 Locations icon.
        probe.setReachable(disk3Path, true)
        probe.setVolumeRoot(disk3Path, true)
        backend.setValidVolumePaths([disk1Path, disk2Path, disk3Path, swapPath])
        await coordinator.handleSystemWake()
        try check(backend.locationOSType(for: disk3Path) == "S004", "Disk3 Locations icon not applied on wake")
        try check(
            coordinator.boundItems[favDisk3.id] == SidebarReconciler.locationsRowSentinel,
            "Disk3 not bound after wake"
        )

        // Switching SwapDisk from regular favorite to Locations-only withdraws its Favorites row and drops it from sidebarOrder.
        try check(configManager.config.sidebarOrder.contains(.favorite(favSwap.id)), "SwapDisk should start in sidebarOrder")
        let previousSwap = configManager.getFavorite(id: favSwap.id)!
        var updatedSwap = previousSwap
        updatedSwap.locationsOnly = true
        try configManager.updateFavorite(updatedSwap)
        await coordinator.favoriteUpdated(updatedSwap, previous: previousSwap)

        try check(!backend.currentRows().contains(where: { $0.path == swapPath }), "SwapDisk Favorites row was not withdrawn")
        try check(backend.locationOSType(for: swapPath) == "S005", "SwapDisk Locations icon was not applied")
        try check(!configManager.config.sidebarOrder.contains(.favorite(favSwap.id)), "SwapDisk remained in sidebarOrder after switching to Locations-only")
    }
}
