import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct SettingsView: View {
    @ObservedObject var vm: WallpaperViewModel
    var onBack: () -> Void

    let monitorModes: [(id: String, title: String, subtitle: String)] = [
        ("Span", "Span (Gabung)", "1 wallpaper dibelah menyambung antar layar"),
        ("PerMonitor", "Individu", "Wallpaper beda di tiap monitor"),
        ("Duplicate", "Duplicate", "Wallpaper sama di semua monitor"),
        ("PrimaryOnly", "Single (Utama)", "Hanya ubah layar utama")
    ]

    let intervals = [
        (5, "5m"),
        (15, "15m"),
        (30, "30m"),
        (60, "1h"),
        (120, "2h"),
        (360, "6h"),
        (720, "12h")
    ]

    let resolutions = [
        (1920, 1080, "1080p"),
        (2560, 1440, "2K QHD"),
        (3840, 2160, "4K UHD")
    ]

    public var body: some View {
        VStack(spacing: 0) {
            // Header with Back button
            HStack {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text("Back")
                            .font(.caption)
                    }
                    .foregroundColor(.pink)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(Color.pink.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Spacer()

                Text("Preferences")
                    .font(.subheadline)
                    .fontWeight(.bold)

                Spacer()

                // Invisible spacer for centering
                Text("Back")
                    .font(.caption)
                    .opacity(0)
                    .padding(.horizontal, 6)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // Rotation Interval
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Rotation Interval", systemImage: "timer")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.pink)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                            ForEach(intervals, id: \.0) { item in
                                let isSelected = vm.config.intervalMinutes == item.0
                                Button(action: {
                                    vm.config.intervalMinutes = item.0
                                    vm.saveConfig()
                                }) {
                                    Text(item.1)
                                        .font(.caption)
                                        .fontWeight(isSelected ? .bold : .regular)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.pink : Color.secondary.opacity(0.12))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Multi-Monitor Setup
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Multi-Monitor Mode", systemImage: "display.2")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.blue)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                            ForEach(monitorModes, id: \.id) { mode in
                                let isSelected = vm.config.multiMonitorMode == mode.id
                                Button(action: {
                                    vm.setMultiMonitorMode(mode.id)
                                }) {
                                    Text(mode.title)
                                        .font(.caption)
                                        .fontWeight(isSelected ? .bold : .regular)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.blue : Color.secondary.opacity(0.12))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if let active = monitorModes.first(where: { $0.id == vm.config.multiMonitorMode }) {
                            Text(active.subtitle)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        if vm.config.multiMonitorMode == "PerMonitor" {
                            Divider()
                                .padding(.vertical, 2)

                            ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { index, screen in
                                let key = String(index)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text("Monitor \(index + 1): \(screen.localizedName)\(index == 0 ? " (Utama)" : "")")
                                            .font(.caption2)
                                            .fontWeight(.semibold)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(vm.displayTitleForMonitor(index))
                                            .font(.caption2)
                                            .foregroundColor(.pink)
                                            .lineLimit(1)
                                    }

                                    HStack(spacing: 6) {
                                        TextField(
                                            "Tag khusus (default: \(vm.config.query))",
                                            text: Binding(
                                                get: { vm.config.monitorQueries[key] ?? "" },
                                                set: {
                                                    if $0.isEmpty {
                                                        vm.config.monitorQueries.removeValue(forKey: key)
                                                    } else {
                                                        vm.config.monitorQueries[key] = $0
                                                    }
                                                    vm.saveConfig()
                                                }
                                            )
                                        )
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption2)

                                        Button(action: { vm.rotateSingleMonitor(index: index) }) {
                                            Image(systemName: "arrow.triangle.2.circlepath")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.pink)
                                        .controlSize(.small)
                                        .disabled(vm.isLoading)
                                        .help("Ganti wallpaper Monitor \(index + 1)")

                                        Button(action: { chooseLocalImageForMonitor(index: index) }) {
                                            Image(systemName: "folder")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .help("Pilih gambar lokal untuk Monitor \(index + 1)")
                                    }
                                }
                                .padding(7)
                                .background(Color.secondary.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Minimum Resolution
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Min Resolution", systemImage: "display")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.purple)

                        HStack(spacing: 6) {
                            ForEach(resolutions, id: \.0) { res in
                                let isSelected = vm.config.minimumWidth == res.0
                                Button(action: {
                                    vm.config.minimumWidth = res.0
                                    vm.config.minimumHeight = res.1
                                    vm.saveConfig()
                                }) {
                                    Text(res.2)
                                        .font(.caption)
                                        .fontWeight(isSelected ? .bold : .regular)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.purple : Color.secondary.opacity(0.12))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Content & System Toggles
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Behaviors", systemImage: "slider.horizontal.3")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.blue)

                        Toggle("Random wallpaper selection", isOn: Binding(
                            get: { vm.config.random },
                            set: { vm.config.random = $0; vm.saveConfig() }
                        ))
                        .font(.caption)

                        Toggle("SFW only (Safe for work)", isOn: Binding(
                            get: { vm.config.sfwOnly },
                            set: { vm.config.sfwOnly = $0; vm.saveConfig() }
                        ))
                        .font(.caption)

                        Toggle("Launch at Login (Auto-start)", isOn: Binding(
                            get: { vm.config.startWithMac },
                            set: { vm.config.startWithMac = $0; vm.saveConfig() }
                        ))
                        .font(.caption)

                        Toggle("Show notification on change", isOn: Binding(
                            get: { vm.config.showNotifications },
                            set: { vm.config.showNotifications = $0; vm.saveConfig() }
                        ))
                        .font(.caption)
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Storage & Cache
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Storage & Cache", systemImage: "internaldrive")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.indigo)

                        Stepper(value: Binding(
                            get: { vm.config.maxCachedWallpapers },
                            set: { vm.config.maxCachedWallpapers = $0; vm.saveConfig() }
                        ), in: 5...100, step: 5) {
                            HStack {
                                Text("Max cache limit:")
                                    .font(.caption)
                                Spacer()
                                Text("\(vm.config.maxCachedWallpapers) files")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }

                        HStack {
                            Text("Cached: \(vm.cachedCount) wallpapers")
                                .font(.caption2)
                                .foregroundColor(.secondary)

                            Spacer()

                            Button("Clear Cache") {
                                vm.clearCache()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        HStack {
                            Button(action: { vm.openCacheFolder() }) {
                                Label("Open Cache", systemImage: "folder")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.accentColor)

                            Spacer()

                            Button(action: { Logger.openLogFolder() }) {
                                Label("View Logs", systemImage: "doc.text")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Wallhaven API Key
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Wallhaven API Key", systemImage: "key.fill")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.orange)

                        SecureField("Paste API key here...", text: Binding(
                            get: { vm.config.wallhavenApiKey },
                            set: { vm.config.wallhavenApiKey = $0; vm.saveConfig() }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                        Text("Optional. Gives higher rate limits & access to private tags.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .frame(height: 380)
        }
        .frame(width: 320)
    }

    private func chooseLocalImageForMonitor(index: Int) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.jpeg, .png, .webP]

        if panel.runModal() == .OK, let url = panel.url {
            vm.setCustomWallpaperForMonitor(index: index, filePath: url.path)
        }
    }
}
