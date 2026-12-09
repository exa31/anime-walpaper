# Konteks Proyek — Anime Wallpaper (`anime-walpaper`)

Terakhir diperbarui: **2026-12-09 (MacBook)**

## 1. Ringkasan Progres Terakhir
- **Perbaikan penuh Multi-Monitor (macOS & Windows) — 4 Mode:**
  - `Span` (Gabung Semua Monitor): pada macOS memotong gambar dengan rasio aspek seragam melintasi bounding box semua display agar sambungan layar presisi; pada Windows memakai `IDesktopWallpaper.SetPosition(Span)`.
  - `PerMonitor` / **Individu** (Tiap Monitor Beda): tiap monitor mendapat wallpaper berbeda, mendukung query kustom per monitor (`monitorQueries`) dan tombol **Next** per monitor, serta langsung mengisi monitor lain dari cache lokal saat pindah mode agar tidak menunggu fetch kosong.
  - `Duplicate` (Semua Monitor Sama): menerapkan wallpaper yang sama ke seluruh monitor aktif (`Fill`).
  - `PrimaryOnly` / **Single** (Hanya Layar Utama): hanya mengganti wallpaper layar utama (index `0`).
- **Automated Tests & Build:**
  - macOS `swift test` lulus **6/6** (termasuk `testSpanCropRectsPreserveEqualAspectScaleAcrossDisplays` & `testBackwardCompatibleConfigDecodingWithoutMonitorQueries`).
  - `/Applications/Anime Wallpaper.app` di MacBook sudah di-build ulang sebelumnya dengan perbaikan ini.
  - `.github/workflows/ci.yml` diperbarui agar `windows-latest` juga memverifikasi kompilasi `AnimeWallpaper.csproj` (`dotnet build -c Release`) selain xUnit `AnimeWallpaper.Tests`.
  - Rule sinkronisasi lintas perangkat (`.agent/rules/sync-context.md`) sudah ditambahkan dan di-track di Git.

## 2. File Utama yang Dikerjakan
- **Windows (C# / WPF `.NET 8`):**
  - `Models/AppConfig.cs`, `Models/AppState.cs` — field `MultiMonitorMode`, `MonitorQueries`, `MonitorWallpaperPaths/Ids/Resolutions`, dan `Clone()`.
  - `Services/WallpaperService.cs` — `IDesktopWallpaper` COM multi-monitor (`GetActiveMonitors`, `GetMonitorLabels`, `SetDesktopWallpapersPerMonitor`, `SetDesktopWallpaperForMonitor`) + cache preserve multi-path.
  - `Services/WallpaperRotatorEngine.cs` — `SetMultiMonitorModeAsync`, `RotateSingleMonitorAsync`, rotasi per-monitor tanpa duplikasi ID antar monitor.
  - `ViewModels/MainViewModel.cs`, `MainWindow.xaml` — dropdown 4 mode multi-monitor dan panel kartu per-monitor (custom query + tombol `Next`) saat mode `PerMonitor` aktif.
- **macOS (Swift / SwiftUI):**
  - `macos/Sources/Models/AppConfig.swift`, `macos/Sources/Models/AppState.swift`
  - `macos/Sources/Services/WallpaperService.swift` — crop `Span` lintas layar & apply per-screen.
  - `macos/Sources/ViewModels/WallpaperViewModel.swift`, `macos/Sources/Views/SettingsView.swift`
  - `macos/Tests/AnimeWallpaperTests/AnimeWallpaperTests.swift`
- **CI / Otomasi:**
  - `.github/workflows/ci.yml`, `.github/workflows/release.yml`

## 3. Keputusan Teknis & Arsitektur
- **Per-Monitor Cache Preservation:** `PruneCache` dan `ClearCache` menerima `ISet<string> preservedPaths` (semua wallpaper aktif di tiap monitor), bukan hanya 1 path primary, agar wallpaper monitor sekunder tidak terhapus otomatis.
- **Backward-Compatible Config:** `MonitorQueries` dan dictionary state per-monitor bersifat opsional dengan fallback kosong saat decode JSON lama.
- **Zero Secrets:** Jangan pernah menyimpan Wallhaven API key, token, atau kredensial di file `.agent/CONTEXT.md` atau repo.

## 4. Error / Blocker yang Masih Terbuka
- Verifikasi visual UI & COM `IDesktopWallpaper` secara langsung pada setup multi-monitor Windows fisik belum dicoba di PC Windows (validasi kompilasi & unit test berjalan lewat CI `windows-latest`).
- Pengujian `tests/AnimeWallpaper.Tests` saat ini mereferensikan `linux/AnimeWallpaper.Linux.csproj`; unit test khusus logic Windows WPF/multi-monitor bisa ditambah di sesi berikutnya di PC Windows.

## 5. Langkah Konkret Berikutnya (di PC Windows)
1. Jalankan `git pull` di repo `anime-walpaper` pada PC Windows (rule `.agent/rules/sync-context.md` akan aktif otomatis).
2. Jalankan aplikasi di Windows dengan 2+ monitor dan uji pergantian 4 mode: **Span**, **Individu (PerMonitor)** (termasuk custom query & tombol `Next` per monitor), **Duplicate**, dan **Single (PrimaryOnly)**.
3. Jika diperlukan, tambahkan unit test khusus logika pemilihan wallpaper multi-monitor di `tests/AnimeWallpaper.Tests`.
4. Perbarui `.agent/CONTEXT.md` setelah pengujian selesai.
