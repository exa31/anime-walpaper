# Konteks Proyek — Anime Wallpaper (`anime-walpaper`)

Terakhir diperbarui: **2026-12-10 (PC Windows — Dual Monitor)**

## 1. Ringkasan Progres Terakhir
- **Pengujian & Perbaikan Langsung Multi-Monitor di Windows (2 Monitor 1920x1080):**
  - **Bug Kritis Ditemukan & Diperbaiki:** `DesktopWallpaperCoClass` di `Services/WallpaperService.cs` sebelumnya memakai CLSID salah (`C2CF3116-...`), sehingga seluruh panggilan COM `IDesktopWallpaper` gagal dengan `REGDB_E_CLASSNOTREG (0x80040154)` dan membuat mode `PerMonitor` serta `PrimaryOnly` gagal total. Diperbaiki ke CLSID resmi Windows `C2CF3110-460E-4FC1-B9D0-8A1C0C9CC4BD` + signature `Enable(bool)`.
  - **Urutan Monitor Deterministik:** `GetActiveMonitors` & fallback `Screen.AllScreens` kini mengurutkan monitor utama (`Primary` / `Left == 0 && Top == 0`) selalu di indeks `0`, lalu berdasarkan koordinat `Left`, `Top`.
  - **Perbaikan UI & Engine Windows:**
    - `MainWindow.xaml`: banner notifikasi (`UserNotification`) sebelumnya default `Collapsed` sehingga tidak pernah tampil; diperbaiki menjadi `Visible` saat ada pesan.
    - `Services/WallpaperRotatorEngine.cs`: `RotateSingleMonitorAsync` untuk monitor sekunder kini memancarkan `WallpaperChanged` dengan `first.Path` yang sesuai item barunya (tidak lagi mismatch dengan gambar monitor utama).
    - `ViewModels/MainViewModel.cs`: `RefreshMonitorItems()` diperbarui in-place agar tidak memutus fokus saat mengetik custom query per monitor.
    - `App.xaml.cs`: event `OnEngineStatusChanged` & `OnEngineWallpaperChanged` di-marshal ke UI thread via `Dispatcher.BeginInvoke`.
    - `Services/ConfigService.cs`: null-guard untuk dictionary config/state saat membaca JSON versi lama.
- **Automated Tests & Live Verification:**
  - `dotnet build AnimeWallpaper.csproj -c Release`: **0 warning, 0 error** (memakai SDK `.NET 8.0.424` di `%USERPROFILE%\.dotnet\dotnet.exe`).
  - `dotnet test tests/AnimeWallpaper.Tests -c Release`: lulus **37/37**.
  - Live COM verification di dual-monitor Windows lulus penuh untuk keempat mode: **Span** (`Position=5`), **Duplicate** (`Position=4`, kedua layar sama), **PerMonitor/Individu** (`Position=4`, layar 1 & 2 berbeda), dan **PrimaryOnly/Single** (hanya layar utama berubah, layar 2 tetap), serta logika `WallpaperRotatorEngine` (custom query per monitor, anti-duplikat, cache preservation).
  - macOS `swift test` sebelumnya lulus **6/6**.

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
- Catatan lingkungan lokal PC Windows: `C:\Program Files\dotnet\dotnet.exe` (urutan pertama di `PATH`) hanya berisi runtime tanpa SDK; SDK `.NET 8.0.424` berada di `%USERPROFILE%\.dotnet\dotnet.exe` (sudah ditangani otomatis oleh `scripts/build-release.ps1`).
- Tidak ada blocker terbuka; seluruh 4 mode multi-monitor terverifikasi di macOS & Windows.

## 5. Langkah Konkret Berikutnya
1. Jika ingin mempublikasikan installer/EXE rilis terbaru untuk pemakaian harian di Windows, jalankan `scripts/build-release.ps1` atau buat tag rilis baru.
2. Opsional: tambah unit test khusus Windows WPF/multi-monitor di project test terpisah `net8.0-windows` untuk CI `windows-latest`.
