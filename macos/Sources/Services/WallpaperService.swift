import Foundation
import AppKit

public protocol WallpaperServiceProtocol: Sendable {
    var cacheDirectory: URL { get }
    func downloadWallpaper(id: String, imageUrl: String) async -> String?
    func setDesktopWallpaper(filePath: String, mode: String) -> Bool
    func setDesktopWallpaper(filePath: String) -> Bool
    func setDesktopWallpapersPerMonitor(pathsByScreenIndex: [Int: String], fallbackPath: String?) -> Bool
    func pruneCache(maxWallpapers: Int, currentWallpaperPath: String?)
    func pruneCache(maxWallpapers: Int, preservedPaths: Set<String>)
    func clearCache(currentWallpaperPath: String?)
    func clearCache(preservedPaths: Set<String>)
    func openCacheFolder()
    func getCachedCount() -> Int
    func getCachedImagePaths() -> [String]
}

public final class WallpaperService: WallpaperServiceProtocol, @unchecked Sendable {
    private let session: URLSession

    public var cacheDirectory: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        let dir = pictures.appendingPathComponent("AnimeWallpapers")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func downloadWallpaper(id: String, imageUrl: String) async -> String? {
        guard let remoteUrl = URL(string: imageUrl) else {
            Logger.error("Invalid wallpaper URL: \(imageUrl)")
            return nil
        }

        var ext = remoteUrl.pathExtension.lowercased()
        if ext.isEmpty || (ext != "png" && ext != "jpg" && ext != "jpeg") {
            ext = "jpg"
        }

        let targetFileName = "wallhaven-\(id).\(ext)"
        let targetFile = cacheDirectory.appendingPathComponent(targetFileName)

        // Check if file already exists in cache with valid size (>10KB)
        if FileManager.default.fileExists(atPath: targetFile.path) {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: targetFile.path),
               let size = attrs[.size] as? Int64, size > 10240 {
                Logger.info("Wallpaper already in cache: \(targetFileName)")
                return targetFile.path
            }
        }

        Logger.info("Downloading wallpaper \(id) from \(imageUrl)...")
        let tempFile = cacheDirectory.appendingPathComponent("temp_\(UUID().uuidString).tmp")

        do {
            let (tempLocation, response) = try await session.download(from: remoteUrl)
            guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
                Logger.error("Download failed with non-200 HTTP response for wallpaper \(id)")
                return nil
            }

            // Move from system temp to our tempFile
            if FileManager.default.fileExists(atPath: tempFile.path) {
                try? FileManager.default.removeItem(at: tempFile)
            }
            try FileManager.default.moveItem(at: tempLocation, to: tempFile)

            let attrs = try FileManager.default.attributesOfItem(atPath: tempFile.path)
            let size = attrs[.size] as? Int64 ?? 0
            if size < 10240 {
                Logger.warn("Downloaded file too small (\(size) bytes). Discarding.")
                try? FileManager.default.removeItem(at: tempFile)
                return nil
            }

            if FileManager.default.fileExists(atPath: targetFile.path) {
                try? FileManager.default.removeItem(at: targetFile)
            }
            try FileManager.default.moveItem(at: tempFile, to: targetFile)

            // Ensure file has 0644 permissions so WallpaperAgent and WindowServer can read it
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: targetFile.path)

            Logger.info("Successfully cached wallpaper \(id) (\(size / 1024) KB) -> \(targetFileName)")
            return targetFile.path
        } catch {
            Logger.error("Error downloading wallpaper \(id) from \(imageUrl)", error: error)
            try? FileManager.default.removeItem(at: tempFile)
            return nil
        }
    }

    public func setDesktopWallpaper(filePath: String) -> Bool {
        return setDesktopWallpaper(filePath: filePath, mode: "Span")
    }

    public func setDesktopWallpaper(filePath: String, mode: String = "Span") -> Bool {
        guard FileManager.default.fileExists(atPath: filePath) else {
            Logger.error("Cannot set desktop wallpaper: file does not exist at \(filePath)")
            return false
        }

        // Guarantee 0644 permissions before applying
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: filePath)

        let fileUrl = URL(fileURLWithPath: filePath)
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            Logger.error("No screens available.")
            return false
        }

        Logger.info("Applying wallpaper to \(screens.count) screen(s) [Mode: \(mode)]: \(filePath)")

        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
            .allowClipping: true
        ]

        // PrimaryOnly ("Single"): strictly update screens[0] (the primary menu-bar display) and leave others untouched
        if mode == "PrimaryOnly" {
            let primary = screens[0]
            do {
                try NSWorkspace.shared.setDesktopImageURL(fileUrl, for: primary, options: options)
                Logger.info("Successfully set wallpaper on Primary Screen 0 [\(primary.localizedName)]")
                return true
            } catch {
                Logger.error("Failed to set wallpaper on Primary Screen 0 [\(primary.localizedName)]", error: error)
                return false
            }
        }

        var targetUrls: [URL] = []
        if mode == "Span" && screens.count > 1 {
            targetUrls = sliceImageForSpan(sourceUrl: fileUrl, screens: screens)
        } else {
            targetUrls = Array(repeating: fileUrl, count: screens.count)
        }

        var anySuccess = false
        for (index, screen) in screens.enumerated() {
            let screenUrl = index < targetUrls.count ? targetUrls[index] : fileUrl
            do {
                try NSWorkspace.shared.setDesktopImageURL(screenUrl, for: screen, options: options)
                Logger.info("Successfully set wallpaper on Screen \(index) [\(screen.localizedName)]")
                anySuccess = true
            } catch {
                Logger.error("Failed to set wallpaper on Screen \(index) [\(screen.localizedName)]", error: error)
            }
        }

        if anySuccess {
            Logger.info("Desktop wallpaper update completed.")
        } else {
            Logger.error("Failed to set desktop wallpaper on any screen.")
        }

        return anySuccess
    }

    public func setDesktopWallpapersPerMonitor(pathsByScreenIndex: [Int: String], fallbackPath: String?) -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }

        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
            .allowClipping: true
        ]

        var anySuccess = false
        for (index, screen) in screens.enumerated() {
            let candidate = pathsByScreenIndex[index] ?? fallbackPath
            guard let path = candidate, !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
                continue
            }

            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
            let url = URL(fileURLWithPath: path)
            do {
                try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
                Logger.info("Successfully set PerMonitor wallpaper on Screen \(index) [\(screen.localizedName)]: \((path as NSString).lastPathComponent)")
                anySuccess = true
            } catch {
                Logger.error("Failed to set PerMonitor wallpaper on Screen \(index) [\(screen.localizedName)]", error: error)
            }
        }
        return anySuccess
    }

    /// Computes normalized aspect-fill crop rectangles per screen so span slices align pixel-accurately across bezels.
    public static func computeSpanCropRects(imageSize: CGSize, screenFrames: [CGRect]) -> [CGRect] {
        guard imageSize.width > 0, imageSize.height > 0, !screenFrames.isEmpty else { return [] }

        let unionFrame = screenFrames.dropFirst().reduce(screenFrames[0]) { $0.union($1) }
        guard unionFrame.width > 0, unionFrame.height > 0 else { return [] }

        let imgAspect = imageSize.width / imageSize.height
        let unionAspect = unionFrame.width / unionFrame.height

        // First aspect-fill crop the source image to match the exact aspect ratio of the multi-monitor unionFrame
        let coverX: CGFloat
        let coverY: CGFloat
        let coverW: CGFloat
        let coverH: CGFloat

        if imgAspect > unionAspect {
            coverH = imageSize.height
            coverW = coverH * unionAspect
            coverX = (imageSize.width - coverW) * 0.5
            coverY = 0
        } else {
            coverW = imageSize.width
            coverH = coverW / unionAspect
            coverX = 0
            coverY = (imageSize.height - coverH) * 0.5
        }

        return screenFrames.map { frame in
            let relX = (frame.minX - unionFrame.minX) / unionFrame.width
            // CGImage origin is top-left while AppKit NSScreen coordinates have origin at bottom-left
            let relY = (unionFrame.maxY - frame.maxY) / unionFrame.height
            let relW = frame.width / unionFrame.width
            let relH = frame.height / unionFrame.height

            let rawRect = CGRect(
                x: (coverX + relX * coverW).rounded(),
                y: (coverY + relY * coverH).rounded(),
                width: max(1, (relW * coverW).rounded()),
                height: max(1, (relH * coverH).rounded())
            )
            return rawRect.intersection(CGRect(origin: .zero, size: imageSize))
        }
    }

    private func sliceImageForSpan(sourceUrl: URL, screens: [NSScreen]) -> [URL] {
        guard let imageSource = CGImageSourceCreateWithURL(sourceUrl as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
              !screens.isEmpty else {
            return Array(repeating: sourceUrl, count: screens.count)
        }

        let slicesDir = cacheDirectory.appendingPathComponent("Slices")
        try? FileManager.default.createDirectory(at: slicesDir, withIntermediateDirectories: true)

        // Clean previous span slices so macOS WallpaperAgent never reuses stale cached paths
        if let oldSlices = try? FileManager.default.contentsOfDirectory(at: slicesDir, includingPropertiesForKeys: nil) {
            for old in oldSlices {
                try? FileManager.default.removeItem(at: old)
            }
        }
        // Also remove any legacy root-level span_screen_*.jpg from earlier versions
        if let rootFiles = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for f in rootFiles where f.lastPathComponent.hasPrefix("span_screen_") {
                try? FileManager.default.removeItem(at: f)
            }
        }

        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let cropRects = Self.computeSpanCropRects(imageSize: imageSize, screenFrames: screens.map(\.frame))
        let stem = sourceUrl.deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        var resultUrls: [URL] = []

        for (index, cropRect) in cropRects.enumerated() {
            if !cropRect.isEmpty, let cropped = cgImage.cropping(to: cropRect) {
                let targetUrl = slicesDir.appendingPathComponent("span_\(stem)_s\(index)_\(stamp).jpg")
                if let dest = CGImageDestinationCreateWithURL(targetUrl as CFURL, "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, cropped, nil)
                    if CGImageDestinationFinalize(dest) {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: targetUrl.path)
                        resultUrls.append(targetUrl)
                        continue
                    }
                }
            }
            resultUrls.append(sourceUrl)
        }

        return resultUrls
    }

    public func pruneCache(maxWallpapers: Int, currentWallpaperPath: String?) {
        var preserved = Set<String>()
        if let current = currentWallpaperPath, !current.isEmpty {
            preserved.insert(current)
        }
        pruneCache(maxWallpapers: maxWallpapers, preservedPaths: preserved)
    }

    public func pruneCache(maxWallpapers: Int, preservedPaths: Set<String>) {
        guard maxWallpapers > 0 else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles)
            let imageFiles = files.filter { url in
                let ext = url.pathExtension.lowercased()
                return !url.lastPathComponent.hasPrefix("span_screen_") && ["jpg", "jpeg", "png", "webp"].contains(ext)
            }

            guard imageFiles.count > maxWallpapers else { return }

            let sorted = imageFiles.sorted { u1, u2 in
                let d1 = (try? u1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
                let d2 = (try? u2.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
                return d1 < d2 // Oldest first
            }

            var toRemove = imageFiles.count - maxWallpapers
            for file in sorted {
                if toRemove <= 0 { break }
                if preservedPaths.contains(file.path) {
                    continue // Strictly preserve active wallpapers across all monitors
                }
                try? FileManager.default.removeItem(at: file)
                Logger.info("Pruned old wallpaper cache: \(file.lastPathComponent)")
                toRemove -= 1
            }
        } catch {
            Logger.error("Failed to prune wallpaper cache", error: error)
        }
    }

    public func clearCache(currentWallpaperPath: String?) {
        var preserved = Set<String>()
        if let current = currentWallpaperPath, !current.isEmpty {
            preserved.insert(current)
        }
        clearCache(preservedPaths: preserved)
    }

    public func clearCache(preservedPaths: Set<String>) {
        do {
            let files = try FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            for file in files {
                if preservedPaths.contains(file.path) || file.lastPathComponent == "Slices" {
                    continue
                }
                try? FileManager.default.removeItem(at: file)
            }
            Logger.info("Cache cleared (active wallpapers preserved).")
        } catch {
            Logger.error("Failed to clear cache", error: error)
        }
    }

    public func openCacheFolder() {
        NSWorkspace.shared.open(cacheDirectory)
    }

    public func getCachedImagePaths() -> [String] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else {
            return []
        }
        return files
            .filter { url in
                let name = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                return !name.hasPrefix("span_screen_") && !name.hasPrefix("temp_") && ["jpg", "jpeg", "png", "webp"].contains(ext)
            }
            .sorted { u1, u2 in
                let d1 = (try? u1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
                let d2 = (try? u2.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
                return d1 > d2
            }
            .map(\.path)
    }

    public func getCachedCount() -> Int {
        return getCachedImagePaths().count
    }
}
