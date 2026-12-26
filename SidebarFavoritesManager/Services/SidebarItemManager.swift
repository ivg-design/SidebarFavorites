import Foundation

/// A single row of Finder's Favorites list.
struct SidebarItem: Equatable, Sendable {
    /// `LSSharedFileListItemGetID` of the row. Measured stable across processes and
    /// across in-place updates, which is what makes it usable as the persisted
    /// binding key in config.json.
    let itemID: UInt32

    /// The label Finder shows. For adopted rows this is the name the user chose.
    let displayName: String

    /// The row's resolved path, or nil when its bookmark can no longer be resolved.
    let path: String?

    /// The row's current `OverrideIcon.OSType`, or nil when it carries no override.
    let osType: String?

    /// Where the row's bookmark was recorded, read without resolving it - set only
    /// when `path` is nil. A row that cannot be resolved right now (a File Provider
    /// domain still starting, a volume not mounted yet) is still a row FOR that
    /// folder; treating it as a row for nothing is what used to unlink a favorite
    /// and then re-insert it, which moves the user's row to the bottom.
    var recordedPath: String? = nil

    /// Where the row points: resolved if possible, otherwise as recorded.
    var location: String? { path ?? recordedPath }

    /// True when this row points at one of `candidates`.
    ///
    /// Prefer this over `candidates.contains(item.path!)`. A bookmark can resolve
    /// through a different but equivalent spelling of the same directory (measured:
    /// a row resolved to `/private/tmp/…` while the caller held `/tmp/…`), and
    /// 0.6.0 users were told to point favorites at symlinks into
    /// `~/Library/CloudStorage`.
    func matches(anyOf candidates: Set<String>) -> Bool {
        guard let path = location else { return false }
        if candidates.contains(path) { return true }
        let forms = Self.equivalentForms(of: path)
        return candidates.contains { !forms.isDisjoint(with: Self.equivalentForms(of: $0)) }
    }

    private static func equivalentForms(of path: String) -> Set<String> {
        let nsPath = path as NSString
        return [path, nsPath.standardizingPath, nsPath.resolvingSymlinksInPath]
    }
}

/// Interface to Finder's Favorites and Locations lists.
///
/// `SidebarItemManager` is the sole production implementation; tests supply an
/// in-memory implementation so recovery logic can be verified without touching
/// the user's real Finder sidebar.
protocol SidebarBackend: Sendable {
    func snapshot() throws -> [SidebarItem]
    func item(withID itemID: UInt32) throws -> SidebarItem?
    @discardableResult
    func upsert(url: URL, displayName: String, osType: String, expecting itemID: UInt32?) throws -> SidebarItemManager.UpsertResult
    func setOSType(_ osType: String, itemID: UInt32) throws
    func clearOSType(url: URL, displayName: String) throws
    @discardableResult
    func setVolumeOSType(_ osType: String?, path: String) throws -> Bool
    func place(url: URL, displayName: String, after anchorID: UInt32?) throws
    func remove(itemID: UInt32) throws
}

extension SidebarBackend {
    @discardableResult
    func upsert(url: URL, displayName: String, osType: String) throws -> SidebarItemManager.UpsertResult {
        try upsert(url: url, displayName: displayName, osType: osType, expecting: nil)
    }
}

/// Swift facade over `SFLBridge`, the only code in the project that touches
/// `LSSharedFileList`.
///
/// Deliberately not `@MainActor`: `FavoriteSyncCoordinator` drives this from a
/// detached task so the Launch Services round-trips never block the UI.
///
/// Finder's Favorites list **de-duplicates by URL**. Inserting a URL that is
/// already present is an in-place upsert — the row keeps its position and its
/// persistent item ID while its display name and icon override are updated
/// (measured) — so a second `upsert(url:…)` for the same folder can never produce
/// a duplicate row.
///
/// `@unchecked Sendable` is accurate rather than a shortcut: the class stores no
/// mutable state beyond the lock below, and every list mutation is taken under it.
final class SidebarItemManager: SidebarBackend, @unchecked Sendable {
    static let shared = SidebarItemManager()

    /// Serializes list mutations. Recursive because `upsert` re-snapshots while
    /// holding it. The coordinator already funnels everything through one
    /// reconcile, but Settings' "Remove All Sidebar Icons" can arrive alongside it.
    private let lock = NSRecursiveLock()

    private init() {}

    // MARK: - Reading

    /// Begins observing external changes to Finder's Favorites list on the main
    /// run loop. Returns a token that stops observing when invalidated or
    /// deallocated.
    func observeFavoritesChanges(_ handler: @escaping () -> Void) -> SFLFavoritesObserver? {
        SFLBridge.observeFavoritesChanges(handler)
    }

    /// Every Favorites row, in list order.
    func snapshot() throws -> [SidebarItem] {
        lock.lock()
        defer { lock.unlock() }
        return try loadSnapshot()
    }

    /// The first row resolving to any of `candidates`, or nil.
    func item(matching candidates: Set<String>) throws -> SidebarItem? {
        try snapshot().first { $0.matches(anyOf: candidates) }
    }

    /// The row with this persistent ID, or nil when it is no longer in the list.
    func item(withID itemID: UInt32) throws -> SidebarItem? {
        try snapshot().first { $0.itemID == itemID }
    }

    // MARK: - Writing

    /// What one `upsert` did.
    struct UpsertResult: Sendable {
        /// The row as it stands now, carrying the DURABLE item ID.
        let row: SidebarItem

        /// The row as it was immediately BEFORE the write, when the list already
        /// held one for this URL - so nil means the write genuinely created the
        /// row and non-nil means it patched somebody's existing one.
        ///
        /// Read inside the bridge from the very snapshot the insert anchors
        /// against, which is what makes it usable as the ownership base case: a
        /// row that appeared between the caller's own snapshot and this write is
        /// still reported as pre-existing.
        let preexisting: SidebarItem?
    }

    /// Inserts the folder, or patches the existing row for it in place, then
    /// re-snapshots and returns the row carrying the DURABLE item ID.
    ///
    /// Re-reading is mandatory: the ID on the reference the insert returns is
    /// transient and can differ from the one the list persists.
    /// Passing an expected ID restricts the write to that existing row and
    /// preserves its current Finder label.
    @discardableResult
    func upsert(url: URL, displayName: String, osType: String, expecting itemID: UInt32? = nil) throws -> UpsertResult {
        lock.lock()
        defer { lock.unlock() }

        var previous: NSDictionary?
        do {
            try SFLBridge.upsert(url: url, displayName: displayName, osType: osType,
                                 expectedItemID: itemID.map { NSNumber(value: $0) }, preexisting: &previous)
        } catch {
            throw Self.sidebarError(from: error)
        }

        guard let row = try loadSnapshot().first(where: { $0.matches(anyOf: [url.path]) }),
              itemID == nil || row.itemID == itemID else {
            throw SidebarError.itemNotFound
        }
        return UpsertResult(
            row: row,
            preexisting: (previous as? [String: Any]).flatMap(Self.item(from:))
        )
    }

    /// Applies the icon override to an existing row without touching its name.
    func setOSType(_ osType: String, itemID: UInt32) throws {
        lock.lock()
        defer { lock.unlock() }

        do {
            try SFLBridge.setOSType(osType, itemID: itemID)
        } catch {
            throw Self.sidebarError(from: error)
        }
    }

    /// Removes the icon override, leaving the row itself in place.
    ///
    /// `displayName` MUST be the row's current name — the underlying call rewrites
    /// the label, and omitting it resets the row to the folder's file-system name.
    func clearOSType(url: URL, displayName: String) throws {
        lock.lock()
        defer { lock.unlock() }

        do {
            try SFLBridge.clearOSType(url: url, displayName: displayName)
        } catch {
            throw Self.sidebarError(from: error)
        }
    }

    /// Applies, repairs or clears the icon override on the **Locations** row for
    /// this path. Pass nil to clear.
    ///
    /// A volume appears in Favorites only if someone put it there, but Finder
    /// always lists it under Locations - so a favorite pointing at a volume has
    /// two rows on screen, and icon-ing only one of them looks like a bug. This
    /// keeps the other in step.
    ///
    /// Silently does nothing when the volume is not mounted or Finder is not
    /// showing it: those are ordinary states, not failures.
    /// Returns whether a row was actually found and written. False means Finder
    /// has no row here to patch - the volume is not mounted, or it is a network
    /// share whose Locations entry Finder synthesises from the mount table.
    @discardableResult
    func setVolumeOSType(_ osType: String?, path: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        var patched: ObjCBool = false
        do {
            try SFLBridge.setOSType(osType, volumePath: path, patched: &patched)
        } catch {
            throw Self.sidebarError(from: error)
        }
        return patched.boolValue
    }

    /// Move the row for `url` back to just after `anchorID` (first when nil),
    /// keeping its ID and icon. Never inserts: fails if `url` has no row.
    func place(url: URL, displayName: String, after anchorID: UInt32?) throws {
        lock.lock()
        defer { lock.unlock() }

        do {
            try SFLBridge.place(url: url, displayName: displayName, afterItemID: anchorID.map { NSNumber(value: $0) })
        } catch {
            throw Self.sidebarError(from: error)
        }
    }

    /// Deletes a row. Only ever called for rows this app inserted itself — the
    /// coordinator owns that decision, which is why there is no remove-by-path.
    func remove(itemID: UInt32) throws {
        lock.lock()
        defer { lock.unlock() }

        do {
            try SFLBridge.remove(itemID: itemID)
        } catch {
            throw Self.sidebarError(from: error)
        }
    }

    // MARK: - Private

    /// Snapshot without taking the lock, for callers that already hold it.
    private func loadSnapshot() throws -> [SidebarItem] {
        let rows: [[String: Any]]
        do {
            rows = try SFLBridge.snapshot()
        } catch {
            throw Self.sidebarError(from: error)
        }
        return rows.compactMap(Self.item(from:))
    }

    private static func item(from row: [String: Any]) -> SidebarItem? {
        guard let identifier = row[SFLItemIDKey] as? NSNumber else { return nil }
        return SidebarItem(
            itemID: identifier.uint32Value,
            displayName: row[SFLItemDisplayNameKey] as? String ?? "",
            path: row[SFLItemPathKey] as? String,
            osType: row[SFLItemOSTypeKey] as? String,
            recordedPath: row[SFLItemRecordedPathKey] as? String
        )
    }

    private static func sidebarError(from error: Error) -> SidebarError {
        if let sidebarError = error as? SidebarError {
            return sidebarError
        }
        let nsError = error as NSError
        guard nsError.domain == SFLBridgeErrorDomain else {
            return .operationFailed(nsError.localizedDescription)
        }
        switch nsError.code {
        case SFLBridgeErrorCode.listUnavailable.rawValue:
            return .listUnavailable
        case SFLBridgeErrorCode.itemNotFound.rawValue:
            return .itemNotFound
        default:
            return .operationFailed(nsError.localizedDescription)
        }
    }

    enum SidebarError: LocalizedError {
        case listUnavailable
        case itemNotFound
        case operationFailed(String)

        var errorDescription: String? {
            switch self {
            case .listUnavailable:
                return "Finder's Favorites list is unavailable."
            case .itemNotFound:
                return "That sidebar row is no longer in Finder's Favorites."
            case .operationFailed(let message):
                return message
            }
        }
    }
}
