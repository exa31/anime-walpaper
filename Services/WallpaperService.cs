using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace AnimeWallpaper.Services;

public interface IWallpaperService
{
    string CacheDirectory { get; }
    Task<string?> DownloadWallpaperAsync(string id, string imageUrl, CancellationToken cancellationToken = default);
    bool SetDesktopWallpaper(string filePath, string mode = "Span");
    bool SetDesktopWallpaperForMonitor(int monitorIndex, string filePath);
    bool SetDesktopWallpapersPerMonitor(IReadOnlyDictionary<int, string> pathsByMonitor, string? fallbackPath = null);
    int GetMonitorCount();
    IReadOnlyList<string> GetMonitorLabels();
    List<string> GetCachedImagePaths();
    void PruneCache(int maxWallpapers, string? currentWallpaperPath);
    void PruneCache(int maxWallpapers, ISet<string> preservedPaths);
    void ClearCache(string? currentWallpaperPath);
    void ClearCache(ISet<string> preservedPaths);
    void OpenCacheFolder();
    int GetCachedCount();
}

public class WallpaperService : IWallpaperService
{
    private const int SPI_SETDESKWALLPAPER = 0x0014;
    private const int SPIF_UPDATEINIFILE = 0x01;
    private const int SPIF_SENDCHANGE = 0x02;

    [DllImport("user32.dll", CharSet = CharSet.Auto, SetLastError = true)]
    private static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);

    private readonly HttpClient _httpClient;

    public string CacheDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.MyPictures),
        "AnimeWallpapers"
    );

    public WallpaperService(HttpClient? httpClient = null)
    {
        _httpClient = httpClient ?? new HttpClient();
    }

    public async Task<string?> DownloadWallpaperAsync(string id, string imageUrl, CancellationToken cancellationToken = default)
    {
        try
        {
            // Security validation
            if (string.IsNullOrWhiteSpace(id) || !System.Text.RegularExpressions.Regex.IsMatch(id, "^[a-zA-Z0-9_-]{1,64}$"))
            {
                Logger.Error($"Security warning: Blocked invalid wallpaper ID '{id}'");
                return null;
            }

            if (!Uri.TryCreate(imageUrl, UriKind.Absolute, out var validatedUri) ||
                validatedUri.Scheme != Uri.UriSchemeHttps ||
                (!validatedUri.Host.Equals("wallhaven.cc", StringComparison.OrdinalIgnoreCase) && !validatedUri.Host.EndsWith(".wallhaven.cc", StringComparison.OrdinalIgnoreCase)))
            {
                Logger.Error($"Security warning: Blocked unauthorized or non-HTTPS wallpaper URL '{imageUrl}'");
                return null;
            }

            if (!Directory.Exists(CacheDirectory))
            {
                Directory.CreateDirectory(CacheDirectory);
            }

            // Determine file extension
            var ext = Path.GetExtension(new Uri(imageUrl).AbsolutePath);
            if (string.IsNullOrWhiteSpace(ext) || (!ext.Equals(".png", StringComparison.OrdinalIgnoreCase) && !ext.Equals(".jpg", StringComparison.OrdinalIgnoreCase) && !ext.Equals(".jpeg", StringComparison.OrdinalIgnoreCase)))
            {
                ext = ".jpg";
            }

            var targetFileName = $"wallhaven-{id}{ext}";
            var targetFilePath = Path.Combine(CacheDirectory, targetFileName);

            var fullCacheDir = Path.GetFullPath(CacheDirectory) + Path.DirectorySeparatorChar;
            var fullDestPath = Path.GetFullPath(targetFilePath);
            if (!fullDestPath.StartsWith(fullCacheDir, StringComparison.OrdinalIgnoreCase) &&
                !fullDestPath.Equals(Path.GetFullPath(CacheDirectory), StringComparison.OrdinalIgnoreCase))
            {
                Logger.Error($"Security warning: Target file path escapes cache directory: {targetFilePath}");
                return null;
            }

            // If file already exists and valid size, reuse
            if (File.Exists(targetFilePath))
            {
                var fileInfo = new FileInfo(targetFilePath);
                if (fileInfo.Length > 10240) // > 10KB
                {
                    Logger.Info($"Wallpaper already in cache: {targetFileName}");
                    return targetFilePath;
                }
            }

            Logger.Info($"Downloading wallpaper {id} from {imageUrl}");

            var tempFilePath = Path.Combine(CacheDirectory, $"temp_{Guid.NewGuid():N}.tmp");

            using (var response = await _httpClient.GetAsync(imageUrl, HttpCompletionOption.ResponseHeadersRead, cancellationToken))
            {
                response.EnsureSuccessStatusCode();

                using (var stream = await response.Content.ReadAsStreamAsync(cancellationToken))
                using (var fileStream = new FileStream(tempFilePath, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    await stream.CopyToAsync(fileStream, cancellationToken);
                }
            }

            // Verify file length
            var tempFileInfo = new FileInfo(tempFilePath);
            if (tempFileInfo.Length < 10240)
            {
                Logger.Warn($"Downloaded file for wallpaper {id} is too small ({tempFileInfo.Length} bytes). Discarding.");
                File.Delete(tempFilePath);
                return null;
            }

            // Atomically replace target file
            if (File.Exists(targetFilePath))
            {
                File.Delete(targetFilePath);
            }
            File.Move(tempFilePath, targetFilePath);

            Logger.Info($"Successfully cached wallpaper {id} ({tempFileInfo.Length / 1024} KB) to {targetFileName}");
            return targetFilePath;
        }
        catch (OperationCanceledException)
        {
            Logger.Info($"Download of wallpaper {id} was cancelled.");
            return null;
        }
        catch (Exception ex)
        {
            Logger.Error($"Failed to download wallpaper {id} from {imageUrl}", ex);
            return null;
        }
    }

    [ComImport, Guid("C2CF3110-460E-4FC1-B9D0-8A1C0C9CC4BD")]
    private class DesktopWallpaperCoClass { }

    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDesktopWallpaper
    {
        void SetWallpaper(
            [MarshalAs(UnmanagedType.LPWStr)] string? monitorID,
            [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);

        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetWallpaper(
            [MarshalAs(UnmanagedType.LPWStr)] string? monitorID);

        [return: MarshalAs(UnmanagedType.LPWStr)]
        string GetMonitorDevicePathAt(uint monitorIndex);

        [return: MarshalAs(UnmanagedType.U4)]
        uint GetMonitorDevicePathCount();

        void GetMonitorRECT([MarshalAs(UnmanagedType.LPWStr)] string monitorID, out NativeRect rect);

        void SetBackgroundColor(uint color);
        uint GetBackgroundColor();

        void SetPosition(DesktopWallpaperPosition position);
        DesktopWallpaperPosition GetPosition();

        void SetSlideshow(IntPtr items);
        IntPtr GetSlideshow();

        void SetSlideshowOptions(uint options, uint slideshowTick);
        void GetSlideshowOptions(out uint options, out uint slideshowTick);

        void AdvanceSlideshow([MarshalAs(UnmanagedType.LPWStr)] string? monitorID, uint direction);
        uint GetStatus();
        void Enable([MarshalAs(UnmanagedType.Bool)] bool enable);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    public enum DesktopWallpaperPosition
    {
        Center = 0,
        Tile = 1,
        Stretch = 2,
        Fit = 3,
        Fill = 4,
        Span = 5
    }

    private static List<(string Id, NativeRect Rect)> GetActiveMonitors(IDesktopWallpaper desktopWallpaper)
    {
        var result = new List<(string Id, NativeRect Rect)>();
        uint count = desktopWallpaper.GetMonitorDevicePathCount();
        for (uint i = 0; i < count; i++)
        {
            try
            {
                string id = desktopWallpaper.GetMonitorDevicePathAt(i);
                if (string.IsNullOrEmpty(id)) continue;
                desktopWallpaper.GetMonitorRECT(id, out var rect);
                if (rect.Right > rect.Left && rect.Bottom > rect.Top)
                {
                    result.Add((id, rect));
                }
            }
            catch
            {
                // Skip disconnected or inactive phantom monitor paths returned by IDesktopWallpaper
            }
        }
        return result
            .OrderByDescending(m => m.Rect.Left == 0 && m.Rect.Top == 0)
            .ThenBy(m => m.Rect.Left)
            .ThenBy(m => m.Rect.Top)
            .ThenBy(m => m.Id, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    public int GetMonitorCount()
    {
        IDesktopWallpaper? desktopWallpaper = null;
        try
        {
            desktopWallpaper = (IDesktopWallpaper)new DesktopWallpaperCoClass();
            return Math.Max(1, GetActiveMonitors(desktopWallpaper).Count);
        }
        catch
        {
            return Math.Max(1, System.Windows.Forms.Screen.AllScreens.Length);
        }
        finally
        {
            if (desktopWallpaper != null) Marshal.ReleaseComObject(desktopWallpaper);
        }
    }

    public IReadOnlyList<string> GetMonitorLabels()
    {
        IDesktopWallpaper? desktopWallpaper = null;
        try
        {
            desktopWallpaper = (IDesktopWallpaper)new DesktopWallpaperCoClass();
            var active = GetActiveMonitors(desktopWallpaper);
            if (active.Count > 0)
            {
                var labels = new List<string>(active.Count);
                for (int i = 0; i < active.Count; i++)
                {
                    var r = active[i].Rect;
                    bool isPrimary = r.Left == 0 && r.Top == 0;
                    labels.Add($"Monitor {i + 1}: {r.Right - r.Left}x{r.Bottom - r.Top}{(isPrimary ? " (Utama)" : "")}");
                }
                return labels;
            }
        }
        catch { }
        finally
        {
            if (desktopWallpaper != null) Marshal.ReleaseComObject(desktopWallpaper);
        }

        var screens = System.Windows.Forms.Screen.AllScreens
            .OrderByDescending(s => s.Primary)
            .ThenBy(s => s.Bounds.Left)
            .ThenBy(s => s.Bounds.Top)
            .ToList();
        return screens.Select((s, i) => $"Monitor {i + 1}: {s.Bounds.Width}x{s.Bounds.Height}{(s.Primary ? " (Utama)" : "")}").ToList();
    }

    public bool SetDesktopWallpaper(string filePath, string mode = "Span")
    {
        try
        {
            if (!File.Exists(filePath))
            {
                Logger.Error($"Cannot set wallpaper. File does not exist: {filePath}");
                return false;
            }

            if (mode.Equals("PrimaryOnly", StringComparison.OrdinalIgnoreCase))
            {
                return SetDesktopWallpaperForMonitor(0, filePath);
            }

            // Attempt via IDesktopWallpaper COM interface
            IDesktopWallpaper? desktopWallpaper = null;
            try
            {
                desktopWallpaper = (IDesktopWallpaper)new DesktopWallpaperCoClass();
                var position = mode.Equals("Span", StringComparison.OrdinalIgnoreCase)
                    ? DesktopWallpaperPosition.Span
                    : DesktopWallpaperPosition.Fill;

                desktopWallpaper.SetPosition(position);
                desktopWallpaper.SetWallpaper(null, filePath);
                Logger.Info($"Desktop wallpaper applied via IDesktopWallpaper (Mode: {mode}): {Path.GetFileName(filePath)}");
                return true;
            }
            catch (Exception ex)
            {
                Logger.Warn($"IDesktopWallpaper COM failed ({ex.Message}), falling back to SystemParametersInfo.");
            }
            finally
            {
                if (desktopWallpaper != null)
                {
                    Marshal.ReleaseComObject(desktopWallpaper);
                }
            }

            // Fallback via registry + SystemParametersInfo
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(@"Control Panel\Desktop", true);
                if (key != null)
                {
                    key.SetValue("WallpaperStyle", mode.Equals("Span", StringComparison.OrdinalIgnoreCase) ? "22" : "10");
                    key.SetValue("TileWallpaper", "0");
                }
            }
            catch (Exception ex)
            {
                Logger.Warn($"Could not update Desktop registry style: {ex.Message}");
            }

            int result = SystemParametersInfo(
                SPI_SETDESKWALLPAPER,
                0,
                filePath,
                SPIF_UPDATEINIFILE | SPIF_SENDCHANGE
            );

            if (result != 0)
            {
                Logger.Info($"Desktop wallpaper applied successfully: {Path.GetFileName(filePath)}");
                return true;
            }
            else
            {
                int errorCode = Marshal.GetLastWin32Error();
                Logger.Error($"SystemParametersInfo returned 0. Win32 Error code: {errorCode}");
                return false;
            }
        }
        catch (Exception ex)
        {
            Logger.Error($"Failed to set desktop wallpaper: {filePath}", ex);
            return false;
        }
    }

    public bool SetDesktopWallpaperForMonitor(int monitorIndex, string filePath)
    {
        return SetDesktopWallpapersPerMonitor(new Dictionary<int, string> { [monitorIndex] = filePath }, null);
    }

    public bool SetDesktopWallpapersPerMonitor(IReadOnlyDictionary<int, string> pathsByMonitor, string? fallbackPath = null)
    {
        IDesktopWallpaper? desktopWallpaper = null;
        try
        {
            desktopWallpaper = (IDesktopWallpaper)new DesktopWallpaperCoClass();
            var activeMonitors = GetActiveMonitors(desktopWallpaper);
            if (activeMonitors.Count == 0) return false;

            desktopWallpaper.SetPosition(DesktopWallpaperPosition.Fill);
            bool anySuccess = false;

            for (int i = 0; i < activeMonitors.Count; i++)
            {
                string? targetPath = pathsByMonitor.TryGetValue(i, out var p) ? p : fallbackPath;
                if (string.IsNullOrEmpty(targetPath) || !File.Exists(targetPath))
                {
                    continue;
                }

                try
                {
                    desktopWallpaper.SetWallpaper(activeMonitors[i].Id, targetPath);
                    Logger.Info($"Set wallpaper for monitor {i} ({activeMonitors[i].Id}): {Path.GetFileName(targetPath)}");
                    anySuccess = true;
                }
                catch (Exception ex)
                {
                    Logger.Warn($"Failed to set wallpaper for monitor {i}: {ex.Message}");
                }
            }

            return anySuccess;
        }
        catch (Exception ex)
        {
            Logger.Error($"Failed to set per-monitor wallpapers: {ex.Message}");
            return false;
        }
        finally
        {
            if (desktopWallpaper != null) Marshal.ReleaseComObject(desktopWallpaper);
        }
    }

    public List<string> GetCachedImagePaths()
    {
        try
        {
            if (!Directory.Exists(CacheDirectory)) return new List<string>();
            return new DirectoryInfo(CacheDirectory)
                .GetFiles("wallhaven-*.*")
                .OrderByDescending(f => f.LastWriteTimeUtc)
                .Select(f => f.FullName)
                .ToList();
        }
        catch
        {
            return new List<string>();
        }
    }

    public void PruneCache(int maxWallpapers, string? currentWallpaperPath)
    {
        var preserved = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrEmpty(currentWallpaperPath))
        {
            preserved.Add(currentWallpaperPath);
        }
        PruneCache(maxWallpapers, preserved);
    }

    public void PruneCache(int maxWallpapers, ISet<string> preservedPaths)
    {
        try
        {
            if (!Directory.Exists(CacheDirectory) || maxWallpapers <= 0)
                return;

            var dir = new DirectoryInfo(CacheDirectory);
            var files = dir.GetFiles("wallhaven-*.*")
                .OrderBy(f => f.LastWriteTimeUtc)
                .ToList();

            if (files.Count <= maxWallpapers)
                return;

            int toDelete = files.Count - maxWallpapers;
            int deleted = 0;

            foreach (var file in files)
            {
                if (deleted >= toDelete) break;

                if (preservedPaths.Contains(file.FullName))
                {
                    continue;
                }

                try
                {
                    file.Delete();
                    deleted++;
                    Logger.Info($"Pruned old wallpaper from cache: {file.Name}");
                }
                catch (Exception ex)
                {
                    Logger.Warn($"Could not delete cache file {file.Name}: {ex.Message}");
                }
            }
        }
        catch (Exception ex)
        {
            Logger.Error("Error pruning wallpaper cache", ex);
        }
    }

    public void ClearCache(string? currentWallpaperPath)
    {
        var preserved = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrEmpty(currentWallpaperPath))
        {
            preserved.Add(currentWallpaperPath);
        }
        ClearCache(preserved);
    }

    public void ClearCache(ISet<string> preservedPaths)
    {
        try
        {
            if (!Directory.Exists(CacheDirectory)) return;

            var dir = new DirectoryInfo(CacheDirectory);
            var files = dir.GetFiles("wallhaven-*.*");
            int deleted = 0;

            foreach (var file in files)
            {
                if (preservedPaths.Contains(file.FullName))
                {
                    continue; // Skip current
                }

                try
                {
                    file.Delete();
                    deleted++;
                }
                catch
                {
                    // Ignore busy files
                }
            }

            Logger.Info($"Cleared wallpaper cache. Deleted {deleted} files.");
        }
        catch (Exception ex)
        {
            Logger.Error("Error clearing wallpaper cache", ex);
        }
    }

    public void OpenCacheFolder()
    {
        try
        {
            if (!Directory.Exists(CacheDirectory))
            {
                Directory.CreateDirectory(CacheDirectory);
            }
            Process.Start(new ProcessStartInfo
            {
                FileName = CacheDirectory,
                UseShellExecute = true
            });
        }
        catch (Exception ex)
        {
            Logger.Error("Failed to open cache directory", ex);
        }
    }

    public int GetCachedCount()
    {
        try
        {
            if (!Directory.Exists(CacheDirectory)) return 0;
            return Directory.GetFiles(CacheDirectory, "wallhaven-*.*").Length;
        }
        catch
        {
            return 0;
        }
    }
}
