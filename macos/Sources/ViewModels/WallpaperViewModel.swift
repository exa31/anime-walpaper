import Foundation
import SwiftUI
import Combine
import ImageIO
import AppKit

@MainActor
public final class WallpaperViewModel: ObservableObject {
    @Published public var config: AppConfig
    @Published public var state: AppState
    @Published public var isLoading: Bool = false
    @Published public var statusMessage: String = "Ready"
    @Published public var cachedCount: Int = 0
    @Published public var currentPreviewImage: NSImage? = nil

    @Published public var nextRotationDate: Date?

    private let wallhavenService: WallhavenServiceProtocol
    private let wallpaperService: WallpaperServiceProtocol
    private let configService: ConfigService
    private let startupService: StartupService
    private let notificationService: NotificationService

    private var rotationTimer: Timer?
    private var screenSyncTask: Task<Void, Never>?
    private var lastRotationAttempt: Date?

    public static let presetQueries = [
        "anime",
        "anime girl",
        "cyberpunk anime",
        "landscape anime",
        "studio ghibli",
        "nature anime",
        "makoto shinkai"
    ]

    public init(
        wallhavenService: WallhavenServiceProtocol = WallhavenService(),
        wallpaperService: WallpaperServiceProtocol = WallpaperService(),
        configService: ConfigService = .shared,
        startupService: StartupService = .shared,
        notificationService: NotificationService = .shared
    ) {
        self.wallhavenService = wallhavenService
        self.wallpaperService = wallpaperService
        self.configService = configService
        self.startupService = startupService
        self.notificationService = notificationService

        self.config = configService.loadConfig()
        self.state = configService.loadState()

        self.cachedCount = wallpaperService.getCachedCount()

        // Sync startup setting with actual system startup state
        if config.startWithMac {
            if !startupService.isEnabled() {
                startupService.setEnabled(true)
            }
        } else {
            self.config.startWithMac = startupService.isEnabled()
        }

        // Load preview thumbnail and reapply saved wallpaper across screens on app launch
        if !state.currentWallpaperPath.isEmpty && FileManager.default.fileExists(atPath: state.currentWallpaperPath) {
            loadPreviewImage(from: state.currentWallpaperPath)

            Task { @MainActor [weak self] in
                // Small buffer to allow macOS WindowServer and external displays to settle
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                self?.reapplyCurrentWallpaper()
            }
        }

        // Reapply wallpaper when screen parameters/monitors connect or disconnect
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenConfigurationChange()
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter

        workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenConfigurationChange()
                self?.scheduleRotationTimer()
            }
        }

        workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenConfigurationChange()
                self?.scheduleRotationTimer()
            }
        }

        // Initial wallpaper fetch if no wallpaper is set yet, otherwise schedule rotation based on lastChanged
        if state.currentWallpaperPath.isEmpty || !FileManager.default.fileExists(atPath: state.currentWallpaperPath) {
            Task {
                await rotateWallpaper(force: false)
            }
        } else {
            scheduleRotationTimer()
        }
    }

    public func saveConfig() {
        configService.saveConfig(config)
        if startupService.isEnabled() != config.startWithMac {
            startupService.setEnabled(config.startWithMac)
        }
        scheduleRotationTimer()
    }

    public func setMultiMonitorMode(_ mode: String) {
        guard config.multiMonitorMode != mode else { return }
        config.multiMonitorMode = mode
        saveConfig()

        let screens = NSScreen.screens
        if mode == "PerMonitor" && screens.count > 1 {
            Task {
                await applyPerMonitorTransition()
            }
        } else {
            reapplyCurrentWallpaper()
            statusMessage = "Mode switched to \(Self.modeDisplayName(mode))"
        }
    }

    public static func modeDisplayName(_ mode: String) -> String {
        switch mode {
        case "Span": return "Span"
        case "PerMonitor": return "Individu"
        case "PrimaryOnly": return "Single"
        default: return "Duplicate"
        }
    }

    public func rotateSingleMonitor(index: Int) {
        Task {
            await rotateMonitors(targetIndices: [index], force: true)
        }
    }

    public func setCustomWallpaperForMonitor(index: Int, filePath: String) {
        guard !filePath.isEmpty, FileManager.default.fileExists(atPath: filePath) else { return }
        if config.multiMonitorMode != "PerMonitor" {
            config.multiMonitorMode = "PerMonitor"
            saveConfig()
        }

        let key = String(index)
        let id = Self.extractId(from: filePath)
        state.monitorWallpaperPaths[key] = filePath
        state.monitorWallpaperIds[key] = id
        if index == 0 {
            state.currentWallpaperPath = filePath
            state.currentWallpaperId = id
            loadPreviewImage(from: filePath)
        }

        let applied = wallpaperService.setDesktopWallpapersPerMonitor(
            pathsByScreenIndex: [index: filePath],
            fallbackPath: nil
        )
        if applied {
            configService.saveState(state)
            statusMessage = "Monitor \(index + 1) set to \(id)"
        }
    }

    public func displayTitleForMonitor(_ index: Int) -> String {
        let key = String(index)
        if let id = state.monitorWallpaperIds[key], !id.isEmpty {
            return "#\(id)"
        }
        if let path = state.monitorWallpaperPaths[key], !path.isEmpty {
            return (path as NSString).lastPathComponent
        }
        if !state.currentWallpaperId.isEmpty {
            return "#\(state.currentWallpaperId)"
        }
        return "Default"
    }

    private static func extractId(from filePath: String) -> String {
        let name = ((filePath as NSString).lastPathComponent as NSString).deletingPathExtension
        if name.hasPrefix("wallhaven-") {
            return String(name.dropFirst("wallhaven-".count))
        }
        return name
    }

    private func activePreservedPaths() -> Set<String> {
        var paths = Set<String>()
        if !state.currentWallpaperPath.isEmpty {
            paths.insert(state.currentWallpaperPath)
        }
        for path in state.monitorWallpaperPaths.values where !path.isEmpty {
            paths.insert(path)
        }
        return paths
    }

    private func applyPerMonitorTransition() async {
        let screens = NSScreen.screens
        guard screens.count > 1 else {
            reapplyCurrentWallpaper()
            return
        }

        var pathsByIndex: [Int: String] = [:]
        var usedPaths = Set<String>()

        // Preserve Monitor 0's current wallpaper first if valid
        let existing0 = state.monitorWallpaperPaths["0"]
        let primaryPath = (existing0 != nil && FileManager.default.fileExists(atPath: existing0!))
            ? existing0!
            : state.currentWallpaperPath
        if !primaryPath.isEmpty && FileManager.default.fileExists(atPath: primaryPath) {
            pathsByIndex[0] = primaryPath
            usedPaths.insert(primaryPath)
            state.monitorWallpaperPaths["0"] = primaryPath
            if (state.monitorWallpaperIds["0"] ?? "").isEmpty {
                state.monitorWallpaperIds["0"] = state.currentWallpaperId.isEmpty ? Self.extractId(from: primaryPath) : state.currentWallpaperId
            }
        }

        let cachedPaths = wallpaperService.getCachedImagePaths()
        var missingIndices: [Int] = []

        for index in 0..<screens.count {
            if pathsByIndex[index] != nil { continue }
            let key = String(index)
            if let existing = state.monitorWallpaperPaths[key],
               FileManager.default.fileExists(atPath: existing),
               !usedPaths.contains(existing) {
                pathsByIndex[index] = existing
                usedPaths.insert(existing)
                continue
            }

            if let distinctCached = cachedPaths.first(where: { !usedPaths.contains($0) }) {
                pathsByIndex[index] = distinctCached
                usedPaths.insert(distinctCached)
                state.monitorWallpaperPaths[key] = distinctCached
                state.monitorWallpaperIds[key] = Self.extractId(from: distinctCached)
            } else {
                missingIndices.append(index)
            }
        }

        if !pathsByIndex.isEmpty {
            _ = wallpaperService.setDesktopWallpapersPerMonitor(pathsByScreenIndex: pathsByIndex, fallbackPath: nil)
            configService.saveState(state)
            statusMessage = "Mode switched to Individu"
        }

        if !missingIndices.isEmpty {
            await rotateMonitors(targetIndices: missingIndices, force: true)
        }
    }

    public func selectPresetQuery(_ query: String) {
        config.query = query
        saveConfig()
        Task {
            await rotateWallpaper(force: true)
        }
    }

    public func togglePause() {
        state.isPaused.toggle()
        configService.saveState(state)
        if state.isPaused {
            statusMessage = "Paused"
            nextRotationDate = nil
            rotationTimer?.invalidate()
            rotationTimer = nil
        } else {
            statusMessage = "Resumed"
            scheduleRotationTimer()
        }
    }

    public func nextWallpaper() {
        Task {
            await rotateWallpaper(force: true)
        }
    }

    public func rotateWallpaper(force: Bool) async {
        let screens = NSScreen.screens
        if config.multiMonitorMode == "PerMonitor" && screens.count > 1 {
            await rotateMonitors(targetIndices: Array(0..<screens.count), force: force)
            return
        }
        await rotateMonitors(targetIndices: nil, force: force)
    }

    private func rotateMonitors(targetIndices: [Int]?, force: Bool) async {
        guard !isLoading else { return }
        if !force && state.isPaused {
            Logger.info("Rotation skipped: App is paused.")
            return
        }

        isLoading = true
        lastRotationAttempt = Date()
        defer {
            isLoading = false
            scheduleRotationTimer()
        }
        statusMessage = "Searching Wallhaven..."

        do {
            // Single shared wallpaper path (Span, Duplicate, PrimaryOnly, or single monitor)
            guard let indices = targetIndices, !indices.isEmpty else {
                let items = try await wallhavenService.searchWallpapers(config: config)
                guard !items.isEmpty else {
                    statusMessage = "No wallpapers found"
                    return
                }

                var candidate = items.first { !state.usedWallpaperIds.contains($0.id) }
                if candidate == nil {
                    Logger.info("All returned wallpapers recently used. Resetting history pool.")
                    state.usedWallpaperIds.removeAll()
                    candidate = items.randomElement()
                }

                guard let selected = candidate else {
                    statusMessage = "No suitable wallpaper found"
                    return
                }

                statusMessage = "Downloading Wallhaven #\(selected.id)..."
                guard let filePath = await wallpaperService.downloadWallpaper(id: selected.id, imageUrl: selected.path) else {
                    statusMessage = "Download failed"
                    return
                }

                statusMessage = "Setting desktop wallpaper..."
                let applied = wallpaperService.setDesktopWallpaper(filePath: filePath, mode: config.multiMonitorMode)
                if applied {
                    let res = selected.resolution ?? "\(selected.dimensionX ?? 0)x\(selected.dimensionY ?? 0)"
                    state.addUsedId(selected.id)
                    state.currentWallpaperId = selected.id
                    state.currentWallpaperPath = filePath
                    state.currentResolution = res
                    state.lastChanged = Date()
                    lastRotationAttempt = nil

                    configService.saveState(state)
                    wallpaperService.pruneCache(maxWallpapers: config.maxCachedWallpapers, preservedPaths: activePreservedPaths())
                    cachedCount = wallpaperService.getCachedCount()
                    loadPreviewImage(from: filePath)

                    if config.showNotifications {
                        notificationService.sendWallpaperNotification(id: selected.id, resolution: res)
                    }
                    statusMessage = "Updated to #\(selected.id)"
                } else {
                    statusMessage = "Failed to apply wallpaper"
                }
                return
            }

            // PerMonitor ("Individu") path: fetch distinct wallpapers per monitor / custom query
            var cachedPools: [String: [WallhavenItem]] = [:]
            var batchPickedIds = Set<String>()
            // Exclude other monitors' current wallpaper IDs so screens stay distinct
            for (idxStr, existingId) in state.monitorWallpaperIds {
                if let idx = Int(idxStr), !indices.contains(idx), !existingId.isEmpty {
                    batchPickedIds.insert(existingId)
                }
            }

            var assignedItems: [(Int, WallhavenItem)] = []
            for monitorIndex in indices {
                let rawCustom = config.monitorQueries[String(monitorIndex)]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let effectiveQuery = rawCustom.isEmpty ? config.query : rawCustom

                let items: [WallhavenItem]
                if let cached = cachedPools[effectiveQuery] {
                    items = cached
                } else {
                    var queryConfig = config
                    queryConfig.query = effectiveQuery
                    let fetched = try await wallhavenService.searchWallpapers(config: queryConfig)
                    cachedPools[effectiveQuery] = fetched
                    items = fetched
                }

                guard !items.isEmpty else { continue }

                var candidate = items.first { !state.usedWallpaperIds.contains($0.id) && !batchPickedIds.contains($0.id) }
                if candidate == nil {
                    candidate = items.first { !batchPickedIds.contains($0.id) }
                }
                if candidate == nil {
                    candidate = items.randomElement()
                }
                if let chosen = candidate {
                    batchPickedIds.insert(chosen.id)
                    assignedItems.append((monitorIndex, chosen))
                }
            }

            guard !assignedItems.isEmpty else {
                statusMessage = "No wallpapers found"
                return
            }

            var pathsToApply: [Int: String] = [:]
            var appliedRecords: [(Int, WallhavenItem, String)] = []
            for (monitorIndex, item) in assignedItems {
                statusMessage = "Downloading #\(item.id) (Mon \(monitorIndex + 1))..."
                if let path = await wallpaperService.downloadWallpaper(id: item.id, imageUrl: item.path) {
                    pathsToApply[monitorIndex] = path
                    appliedRecords.append((monitorIndex, item, path))
                }
            }

            guard !pathsToApply.isEmpty else {
                statusMessage = "Download failed"
                return
            }

            statusMessage = "Applying per-monitor wallpapers..."
            let applied = wallpaperService.setDesktopWallpapersPerMonitor(pathsByScreenIndex: pathsToApply, fallbackPath: nil)
            if applied {
                for (monitorIndex, item, path) in appliedRecords {
                    let key = String(monitorIndex)
                    let res = item.resolution ?? "\(item.dimensionX ?? 0)x\(item.dimensionY ?? 0)"
                    state.addUsedId(item.id)
                    state.monitorWallpaperPaths[key] = path
                    state.monitorWallpaperIds[key] = item.id
                    state.monitorResolutions[key] = res

                    if monitorIndex == 0 {
                        state.currentWallpaperId = item.id
                        state.currentWallpaperPath = path
                        state.currentResolution = res
                        loadPreviewImage(from: path)
                    }
                }

                state.lastChanged = Date()
                lastRotationAttempt = nil
                configService.saveState(state)
                wallpaperService.pruneCache(maxWallpapers: config.maxCachedWallpapers, preservedPaths: activePreservedPaths())
                cachedCount = wallpaperService.getCachedCount()

                if let first = appliedRecords.first {
                    let summary = appliedRecords.map { "M\($0.0 + 1):#\($0.1.id)" }.joined(separator: " ")
                    if config.showNotifications {
                        let res = first.1.resolution ?? "\(first.1.dimensionX ?? 0)x\(first.1.dimensionY ?? 0)"
                        notificationService.sendWallpaperNotification(id: summary, resolution: res)
                    }
                    statusMessage = "Updated \(summary)"
                }
            } else {
                statusMessage = "Failed to apply wallpaper"
            }
        } catch {
            Logger.error("Failed rotating wallpaper", error: error)
            statusMessage = "Error: \(error.localizedDescription)"
        }
    }

    public func openCacheFolder() {
        wallpaperService.openCacheFolder()
    }

    public func clearCache() {
        wallpaperService.clearCache(preservedPaths: activePreservedPaths())
        cachedCount = wallpaperService.getCachedCount()
    }

    public func openWallhavenPage() {
        guard !state.currentWallpaperId.isEmpty,
              let url = URL(string: "https://wallhaven.cc/w/\(state.currentWallpaperId)") else { return }
        NSWorkspace.shared.open(url)
    }

    public func reapplyCurrentWallpaper() {
        let screens = NSScreen.screens
        if config.multiMonitorMode == "PerMonitor" && screens.count > 1 {
            var pathsByIndex: [Int: String] = [:]
            var uniquePaths = Set<String>()
            for index in 0..<screens.count {
                if let p = state.monitorWallpaperPaths[String(index)], FileManager.default.fileExists(atPath: p) {
                    pathsByIndex[index] = p
                    uniquePaths.insert(p)
                }
            }
            if pathsByIndex.count == screens.count && uniquePaths.count == screens.count {
                Logger.info("Re-applying PerMonitor wallpapers across screens.")
                _ = wallpaperService.setDesktopWallpapersPerMonitor(pathsByScreenIndex: pathsByIndex, fallbackPath: nil)
                return
            }

            Task {
                await applyPerMonitorTransition()
            }
            return
        }

        guard !state.currentWallpaperPath.isEmpty,
              FileManager.default.fileExists(atPath: state.currentWallpaperPath) else { return }
        Logger.info("Re-applying wallpaper across screens [Mode: \(config.multiMonitorMode)].")
        _ = wallpaperService.setDesktopWallpaper(filePath: state.currentWallpaperPath, mode: config.multiMonitorMode)
    }

    public func handleScreenConfigurationChange() {
        let screens = NSScreen.screens
        Logger.info("Screen configuration change detected. Active display count: \(screens.count)")

        screenSyncTask?.cancel()
        screenSyncTask = Task { @MainActor [weak self] in
            guard let self = self else { return }

            self.reapplyCurrentWallpaper()

            // Negotiate external screen reconnection buffer
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self.reapplyCurrentWallpaper()
        }
    }

    public func revealCurrentInFinder() {
        guard !state.currentWallpaperPath.isEmpty,
              FileManager.default.fileExists(atPath: state.currentWallpaperPath) else { return }
        NSWorkspace.shared.selectFile(state.currentWallpaperPath, inFileViewerRootedAtPath: "")
    }

    public func loadPreviewImage(from path: String) {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            self.currentPreviewImage = nil
            return
        }

        Task.detached(priority: .userInitiated) {
            let fileURL = URL(fileURLWithPath: path)
            let imageSourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let imageSource = CGImageSourceCreateWithURL(fileURL as CFURL, imageSourceOptions) else {
                return
            }

            let maxDimensionInPixels: CGFloat = 640
            let downsampleOptions = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimensionInPixels
            ] as [CFString: Any] as CFDictionary

            guard let downsampledImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, downsampleOptions) else {
                return
            }

            let thumbnail = NSImage(cgImage: downsampledImage, size: NSSize(width: downsampledImage.width, height: downsampledImage.height))
            await MainActor.run { [weak self] in
                self?.currentPreviewImage = thumbnail
            }
        }
    }

    public func getNextRotationText(at date: Date = Date()) -> String {
        if state.isPaused {
            return "Paused"
        }
        guard let target = nextRotationDate else {
            return "Calculating..."
        }

        let remaining = Int(target.timeIntervalSince(date))
        if remaining <= 0 {
            return "Rotating soon..."
        } else {
            let m = remaining / 60
            let s = remaining % 60
            if m >= 60 {
                let h = m / 60
                let remM = m % 60
                return "\(h)h \(remM)m"
            } else {
                return String(format: "%02d:%02d", m, s)
            }
        }
    }

    private func scheduleRotationTimer() {
        rotationTimer?.invalidate()
        rotationTimer = nil

        guard !state.isPaused else {
            nextRotationDate = nil
            return
        }

        let minutes = max(1, config.intervalMinutes)
        let interval = TimeInterval(minutes * 60)
        let now = Date()

        if let lastChanged = state.lastChanged {
            let elapsed = now.timeIntervalSince(lastChanged)
            let remaining = interval - elapsed

            if remaining <= 0 {
                // The configured interval has already elapsed since last change
                Logger.info("Rotation interval elapsed (\(Int(elapsed))s elapsed, interval \(Int(interval))s). Triggering rotation.")

                // Prevent rapid loop if recent attempt failed
                let retryDelay: TimeInterval = 60
                if let lastAttempt = lastRotationAttempt, now.timeIntervalSince(lastAttempt) < retryDelay {
                    let waitTime = max(1.0, retryDelay - now.timeIntervalSince(lastAttempt))
                    nextRotationDate = now.addingTimeInterval(waitTime)
                    let timer = Timer(timeInterval: waitTime, repeats: false) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            await self?.rotateWallpaper(force: false)
                        }
                    }
                    RunLoop.main.add(timer, forMode: .common)
                    rotationTimer = timer
                    return
                }

                nextRotationDate = now
                Task { @MainActor [weak self] in
                    await self?.rotateWallpaper(force: false)
                }
                return
            } else {
                // Resume timer with the remaining duration from last change
                Logger.info("Scheduling rotation in \(Int(remaining))s based on lastChanged: \(lastChanged)")
                nextRotationDate = now.addingTimeInterval(remaining)

                let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        await self?.rotateWallpaper(force: false)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                rotationTimer = timer
            }
        } else {
            // First time or no recorded lastChanged: set timer for full interval
            nextRotationDate = now.addingTimeInterval(interval)

            let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.rotateWallpaper(force: false)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            rotationTimer = timer
        }
    }
}
