import Foundation

public struct AppState: Codable {
    public var usedWallpaperIds: [String]
    public var currentWallpaperId: String
    public var currentWallpaperPath: String
    public var currentResolution: String
    public var lastChanged: Date?
    public var isPaused: Bool
    public var monitorWallpaperPaths: [String: String]
    public var monitorWallpaperIds: [String: String]
    public var monitorResolutions: [String: String]

    public init(
        usedWallpaperIds: [String] = [],
        currentWallpaperId: String = "",
        currentWallpaperPath: String = "",
        currentResolution: String = "",
        lastChanged: Date? = nil,
        isPaused: Bool = false,
        monitorWallpaperPaths: [String: String] = [:],
        monitorWallpaperIds: [String: String] = [:],
        monitorResolutions: [String: String] = [:]
    ) {
        self.usedWallpaperIds = usedWallpaperIds
        self.currentWallpaperId = currentWallpaperId
        self.currentWallpaperPath = currentWallpaperPath
        self.currentResolution = currentResolution
        self.lastChanged = lastChanged
        self.isPaused = isPaused
        self.monitorWallpaperPaths = monitorWallpaperPaths
        self.monitorWallpaperIds = monitorWallpaperIds
        self.monitorResolutions = monitorResolutions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.usedWallpaperIds = try c.decodeIfPresent([String].self, forKey: .usedWallpaperIds) ?? []
        self.currentWallpaperId = try c.decodeIfPresent(String.self, forKey: .currentWallpaperId) ?? ""
        self.currentWallpaperPath = try c.decodeIfPresent(String.self, forKey: .currentWallpaperPath) ?? ""
        self.currentResolution = try c.decodeIfPresent(String.self, forKey: .currentResolution) ?? ""
        self.lastChanged = try c.decodeIfPresent(Date.self, forKey: .lastChanged)
        self.isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        self.monitorWallpaperPaths = try c.decodeIfPresent([String: String].self, forKey: .monitorWallpaperPaths) ?? [:]
        self.monitorWallpaperIds = try c.decodeIfPresent([String: String].self, forKey: .monitorWallpaperIds) ?? [:]
        self.monitorResolutions = try c.decodeIfPresent([String: String].self, forKey: .monitorResolutions) ?? [:]
    }

    public mutating func addUsedId(_ id: String, maxTracked: Int = 200) {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        usedWallpaperIds.removeAll { $0 == id }
        usedWallpaperIds.append(id)
        if usedWallpaperIds.count > maxTracked {
            usedWallpaperIds.removeFirst(usedWallpaperIds.count - maxTracked)
        }
    }
}
