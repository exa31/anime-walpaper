import Foundation

public struct AppConfig: Codable, Equatable {
    public var wallhavenApiKey: String
    public var query: String
    public var intervalMinutes: Int
    public var minimumWidth: Int
    public var minimumHeight: Int
    public var sfwOnly: Bool
    public var random: Bool
    public var startWithMac: Bool
    public var maxCachedWallpapers: Int
    public var showNotifications: Bool
    public var multiMonitorMode: String // "Span", "PerMonitor", "Duplicate", "PrimaryOnly"
    public var monitorQueries: [String: String]

    public init(
        wallhavenApiKey: String = "",
        query: String = "anime",
        intervalMinutes: Int = 30,
        minimumWidth: Int = 1920,
        minimumHeight: Int = 1080,
        sfwOnly: Bool = true,
        random: Bool = true,
        startWithMac: Bool = false,
        maxCachedWallpapers: Int = 20,
        showNotifications: Bool = true,
        multiMonitorMode: String = "Span",
        monitorQueries: [String: String] = [:]
    ) {
        self.wallhavenApiKey = wallhavenApiKey
        self.query = query
        self.intervalMinutes = intervalMinutes
        self.minimumWidth = minimumWidth
        self.minimumHeight = minimumHeight
        self.sfwOnly = sfwOnly
        self.random = random
        self.startWithMac = startWithMac
        self.maxCachedWallpapers = maxCachedWallpapers
        self.showNotifications = showNotifications
        self.multiMonitorMode = multiMonitorMode
        self.monitorQueries = monitorQueries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.wallhavenApiKey = try c.decodeIfPresent(String.self, forKey: .wallhavenApiKey) ?? ""
        self.query = try c.decodeIfPresent(String.self, forKey: .query) ?? "anime"
        self.intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 30
        self.minimumWidth = try c.decodeIfPresent(Int.self, forKey: .minimumWidth) ?? 1920
        self.minimumHeight = try c.decodeIfPresent(Int.self, forKey: .minimumHeight) ?? 1080
        self.sfwOnly = try c.decodeIfPresent(Bool.self, forKey: .sfwOnly) ?? true
        self.random = try c.decodeIfPresent(Bool.self, forKey: .random) ?? true
        self.startWithMac = try c.decodeIfPresent(Bool.self, forKey: .startWithMac) ?? false
        self.maxCachedWallpapers = try c.decodeIfPresent(Int.self, forKey: .maxCachedWallpapers) ?? 20
        self.showNotifications = try c.decodeIfPresent(Bool.self, forKey: .showNotifications) ?? true
        self.multiMonitorMode = try c.decodeIfPresent(String.self, forKey: .multiMonitorMode) ?? "Span"
        self.monitorQueries = try c.decodeIfPresent([String: String].self, forKey: .monitorQueries) ?? [:]
    }
}
