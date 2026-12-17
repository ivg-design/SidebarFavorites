import Foundation

/// Main configuration model for the app
struct Config: Codable {
    /// Schema version written by this build.
    /// 1 = 0.5.x/0.6.0 (generated FinderSync icon apps)
    /// 3 = 0.7.0 (single helper bundle + LSSharedFileList icon overrides)
    static let currentVersion = 3

    var version: Int = currentVersion
    var favorites: [Favorite]
    var settings: Settings

    /// SHA-256 of the canonical helper declaration payload that produced the
    /// helper bundle currently on disk. An unchanged digest short-circuits the
    /// whole plist/actool/codesign/lsregister chain.
    var helperDigest: String?

    /// Monotonic counter written as the helper bundle's `CFBundleVersion`,
    /// bumped on every rebuild so LaunchServices sees a new record.
    var helperGeneration: Int = 1

    /// Last-seen Finder Favorites sidebar order, used to restore pruned rows
    /// (e.g. unmounted network shares) back to their previous position instead
    /// of appending them at the bottom.
    var sidebarOrder: [SidebarOrderSlot] = []

    /// One slot in the user's last-seen Finder Favorites sidebar order.
    enum SidebarOrderSlot: Codable, Equatable, Sendable {
        case favorite(UUID)
        case unmanaged(UInt32)

        private enum CodingKeys: String, CodingKey {
            case favoriteID
            case itemID
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let favoriteID = try container.decodeIfPresent(UUID.self, forKey: .favoriteID) {
                self = .favorite(favoriteID)
            } else if let itemID = try container.decodeIfPresent(UInt32.self, forKey: .itemID) {
                self = .unmanaged(itemID)
            } else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "SidebarOrderSlot requires favoriteID or itemID"
                    )
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .favorite(let id):
                try container.encode(id, forKey: .favoriteID)
            case .unmanaged(let id):
                try container.encode(id, forKey: .itemID)
            }
        }
    }

    struct Settings: Codable {
        var launchAtLogin: Bool = false
        var showInMenuBar: Bool = true
        var launchInBackground: Bool = false
        var signingIdentity: SigningIdentity = .automatic

        // Custom coding keys to handle older config files without signingIdentity
        enum CodingKeys: String, CodingKey {
            case launchAtLogin
            case showInMenuBar
            case launchInBackground
            case signingIdentity
        }

        init(launchAtLogin: Bool = false, showInMenuBar: Bool = true, launchInBackground: Bool = false, signingIdentity: SigningIdentity = .automatic) {
            self.launchAtLogin = launchAtLogin
            self.showInMenuBar = showInMenuBar
            self.launchInBackground = launchInBackground
            self.signingIdentity = signingIdentity
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
            showInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
            launchInBackground = try container.decodeIfPresent(Bool.self, forKey: .launchInBackground) ?? false
            signingIdentity = try container.decodeIfPresent(SigningIdentity.self, forKey: .signingIdentity) ?? .automatic
        }
    }

    enum CodingKeys: String, CodingKey {
        case version
        case favorites
        case settings
        case helperDigest
        case helperGeneration
        case sidebarOrder
    }

    init(
        favorites: [Favorite] = [],
        settings: Settings = Settings(),
        version: Int = Config.currentVersion,
        helperDigest: String? = nil,
        helperGeneration: Int = 1,
        sidebarOrder: [SidebarOrderSlot] = []
    ) {
        self.version = version
        self.favorites = favorites
        self.settings = settings
        self.helperDigest = helperDigest
        self.helperGeneration = helperGeneration
        self.sidebarOrder = sidebarOrder
    }

    /// Decodes tolerantly so a 0.6.0 config.json - which has no `version` when
    /// written by the earliest builds and none of the helper keys - loads
    /// without tripping the corrupt-config path. A missing `version` means
    /// "pre-0.7.0", which is what drives migration.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        favorites = try container.decodeIfPresent([Favorite].self, forKey: .favorites) ?? []
        settings = try container.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        helperDigest = try container.decodeIfPresent(String.self, forKey: .helperDigest)
        helperGeneration = try container.decodeIfPresent(Int.self, forKey: .helperGeneration) ?? 1
        sidebarOrder = try container.decodeIfPresent([SidebarOrderSlot].self, forKey: .sidebarOrder) ?? []
    }

    /// Returns enabled favorites only
    var enabledFavorites: [Favorite] {
        favorites.filter { $0.enabled }
    }
}
