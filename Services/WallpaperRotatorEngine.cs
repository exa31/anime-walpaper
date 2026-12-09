using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using AnimeWallpaper.Models;

namespace AnimeWallpaper.Services;

public class WallpaperRotatorEngine
{
    private readonly IConfigService _configService;
    private readonly IWallhavenService _wallhavenService;
    private readonly IWallpaperService _wallpaperService;
    private readonly IStartupService _startupService;

    private readonly System.Timers.Timer _secondTimer;
    private readonly SemaphoreSlim _rotationLock = new(1, 1);

    private int _secondsRemaining;
    private bool _isRotating;
    private string _status = "Initializing";
    private DateTime? _lastRotationAttempt;

    public event Action<string>? StatusChanged;
    public event Action<TimeSpan>? CountdownTicked;
    public event Action<WallhavenItem, string>? WallpaperChanged;
    public event Action<string>? ErrorOccurred;

    public string CurrentStatus => _status;
    public bool IsRotating => _isRotating;
    public bool IsPaused => _configService.State.IsPaused;
    public TimeSpan TimeRemaining => TimeSpan.FromSeconds(Math.Max(0, _secondsRemaining));

    public WallpaperRotatorEngine(
        IConfigService configService,
        IWallhavenService wallhavenService,
        IWallpaperService wallpaperService,
        IStartupService startupService)
    {
        _configService = configService;
        _wallhavenService = wallhavenService;
        _wallpaperService = wallpaperService;
        _startupService = startupService;

        _secondTimer = new System.Timers.Timer(1000);
        _secondTimer.Elapsed += (s, e) => OnSecondTick();
        _secondTimer.AutoReset = true;
    }

    public void Initialize()
    {
        // Sync auto-start with config
        if (_configService.Config.StartWithWindows != _startupService.IsAutoStartEnabled())
        {
            _startupService.SetAutoStart(_configService.Config.StartWithWindows);
        }

        // Listen for system resume from sleep/hibernation
        try
        {
            Microsoft.Win32.SystemEvents.PowerModeChanged += OnPowerModeChanged;
        }
        catch (Exception ex)
        {
            Logger.Warn($"Failed to subscribe to SystemEvents.PowerModeChanged: {ex.Message}");
        }

        bool hasActiveWallpaper = !string.IsNullOrEmpty(_configService.State.CurrentWallpaperPath) &&
                                  File.Exists(_configService.State.CurrentWallpaperPath);

        if (!hasActiveWallpaper)
        {
            Logger.Info("No active wallpaper detected. Initiating first wallpaper fetch...");
            ResetCountdown(triggerIfExpired: false);
            _ = Task.Run(() => TriggerRotationAsync(false));
        }
        else
        {
            Logger.Info($"Existing wallpaper active: {_configService.State.CurrentWallpaperId} ({_configService.State.CurrentWallpaperPath})");
            ResetCountdown(triggerIfExpired: true);
        }

        if (_configService.State.IsPaused)
        {
            SetStatus("Paused");
            _secondTimer.Stop();
        }
        else
        {
            SetStatus("Running");
            _secondTimer.Start();
        }
    }

    private void OnPowerModeChanged(object sender, Microsoft.Win32.PowerModeChangedEventArgs e)
    {
        if (e.Mode == Microsoft.Win32.PowerModes.Resume)
        {
            Logger.Info("System resumed from sleep/hibernation. Syncing rotation countdown...");
            if (!_configService.State.IsPaused)
            {
                ResetCountdown(triggerIfExpired: true);
            }
        }
    }

    public void Pause()
    {
        _configService.State.IsPaused = true;
        _configService.SaveState();
        _secondTimer.Stop();
        SetStatus("Paused");
        Logger.Info("Wallpaper rotator paused.");
    }

    public void Resume()
    {
        _configService.State.IsPaused = false;
        _configService.SaveState();
        ResetCountdown(triggerIfExpired: true);
        _secondTimer.Start();
        SetStatus("Running");
        Logger.Info("Wallpaper rotator resumed.");
    }

    public void TogglePause()
    {
        if (IsPaused)
            Resume();
        else
            Pause();
    }

    public async Task<bool> NextWallpaperAsync()
    {
        return await TriggerRotationAsync(true);
    }

    public async Task<bool> RotateSingleMonitorAsync(int monitorIndex)
    {
        return await RotateMonitorsAsync(new[] { monitorIndex }, manualTrigger: true);
    }

    public async Task SetMultiMonitorModeAsync(string mode)
    {
        if (string.IsNullOrWhiteSpace(mode)) return;
        _configService.Config.MultiMonitorMode = mode;
        _configService.SaveConfig();

        int monitorCount = _wallpaperService.GetMonitorCount();
        if (mode.Equals("PerMonitor", StringComparison.OrdinalIgnoreCase) && monitorCount > 1)
        {
            var pathsByMonitor = new Dictionary<int, string>();
            var usedPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            string? primaryPath = _configService.State.MonitorWallpaperPaths.TryGetValue("0", out var p0) && File.Exists(p0)
                ? p0
                : _configService.State.CurrentWallpaperPath;
            if (!string.IsNullOrEmpty(primaryPath) && File.Exists(primaryPath))
            {
                pathsByMonitor[0] = primaryPath;
                usedPaths.Add(primaryPath);
                _configService.State.MonitorWallpaperPaths["0"] = primaryPath;
                if (!_configService.State.MonitorWallpaperIds.ContainsKey("0") && !string.IsNullOrEmpty(_configService.State.CurrentWallpaperId))
                {
                    _configService.State.MonitorWallpaperIds["0"] = _configService.State.CurrentWallpaperId;
                }
            }

            var cachedPaths = _wallpaperService.GetCachedImagePaths();
            var missingIndices = new List<int>();
            for (int i = 0; i < monitorCount; i++)
            {
                if (pathsByMonitor.ContainsKey(i)) continue;
                string key = i.ToString();
                if (_configService.State.MonitorWallpaperPaths.TryGetValue(key, out var existing) &&
                    File.Exists(existing) &&
                    !usedPaths.Contains(existing))
                {
                    pathsByMonitor[i] = existing;
                    usedPaths.Add(existing);
                    continue;
                }

                string? distinctCached = cachedPaths.FirstOrDefault(c => !usedPaths.Contains(c));
                if (distinctCached != null)
                {
                    pathsByMonitor[i] = distinctCached;
                    usedPaths.Add(distinctCached);
                    _configService.State.MonitorWallpaperPaths[key] = distinctCached;
                    _configService.State.MonitorWallpaperIds[key] = ExtractWallpaperIdFromPath(distinctCached);
                }
                else
                {
                    missingIndices.Add(i);
                }
            }

            if (pathsByMonitor.Count > 0)
            {
                _wallpaperService.SetDesktopWallpapersPerMonitor(pathsByMonitor);
                _configService.SaveState();
            }

            if (missingIndices.Count > 0)
            {
                await RotateMonitorsAsync(missingIndices, manualTrigger: true);
            }
        }
        else if (!string.IsNullOrEmpty(_configService.State.CurrentWallpaperPath) &&
                 File.Exists(_configService.State.CurrentWallpaperPath))
        {
            _wallpaperService.SetDesktopWallpaper(_configService.State.CurrentWallpaperPath, mode);
        }
    }

    public HashSet<string> GetPreservedWallpaperPaths()
    {
        var preserved = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrEmpty(_configService.State.CurrentWallpaperPath))
        {
            preserved.Add(_configService.State.CurrentWallpaperPath);
        }
        foreach (var path in _configService.State.MonitorWallpaperPaths.Values)
        {
            if (!string.IsNullOrEmpty(path))
            {
                preserved.Add(path);
            }
        }
        return preserved;
    }

    private static string ExtractWallpaperIdFromPath(string path)
    {
        var name = Path.GetFileNameWithoutExtension(path);
        return name.StartsWith("wallhaven-", StringComparison.OrdinalIgnoreCase)
            ? name.Substring("wallhaven-".Length)
            : name;
    }

    public void UpdateInterval(int minutes)
    {
        _configService.Config.IntervalMinutes = Math.Max(1, minutes);
        _configService.SaveConfig();
        ResetCountdown(triggerIfExpired: true);
        Logger.Info($"Interval updated to {minutes} minutes.");
    }

    private void ResetCountdown(bool triggerIfExpired = true)
    {
        var intervalMinutes = Math.Max(1, _configService.Config.IntervalMinutes);
        var intervalSeconds = intervalMinutes * 60;
        var now = DateTime.Now;

        if (_configService.State.LastChanged.HasValue)
        {
            var elapsed = now - _configService.State.LastChanged.Value;
            var remaining = intervalSeconds - (int)elapsed.TotalSeconds;

            if (remaining <= 0)
            {
                // Interval has already elapsed since last change
                Logger.Info($"Rotation interval elapsed ({(int)elapsed.TotalSeconds}s elapsed, interval {intervalSeconds}s).");

                // Check retry delay to prevent rapid loop on failure
                const int retryDelay = 60;
                if (_lastRotationAttempt.HasValue && (now - _lastRotationAttempt.Value).TotalSeconds < retryDelay)
                {
                    _secondsRemaining = Math.Max(1, retryDelay - (int)(now - _lastRotationAttempt.Value).TotalSeconds);
                    CountdownTicked?.Invoke(TimeRemaining);
                    return;
                }

                _secondsRemaining = 0;
                CountdownTicked?.Invoke(TimeRemaining);

                if (triggerIfExpired && !_configService.State.IsPaused && !_isRotating)
                {
                    _ = Task.Run(() => TriggerRotationAsync(false));
                }
                return;
            }

            _secondsRemaining = remaining;
            Logger.Info($"Countdown set to {remaining}s based on lastChanged: {_configService.State.LastChanged.Value}");
        }
        else
        {
            _secondsRemaining = intervalSeconds;
        }

        CountdownTicked?.Invoke(TimeRemaining);
    }

    private void OnSecondTick()
    {
        if (_configService.State.IsPaused) return;

        if (_secondsRemaining > 0)
        {
            _secondsRemaining--;
            CountdownTicked?.Invoke(TimeRemaining);
        }

        if (_secondsRemaining <= 0)
        {
            if (!_isRotating)
            {
                _ = Task.Run(() => TriggerRotationAsync(false));
            }
        }
    }

    private async Task<bool> TriggerRotationAsync(bool manualTrigger)
    {
        int monitorCount = _wallpaperService.GetMonitorCount();
        if (_configService.Config.MultiMonitorMode.Equals("PerMonitor", StringComparison.OrdinalIgnoreCase) && monitorCount > 1)
        {
            return await RotateMonitorsAsync(Enumerable.Range(0, monitorCount).ToList(), manualTrigger);
        }
        return await RotateMonitorsAsync(null, manualTrigger);
    }

    private async Task<bool> RotateMonitorsAsync(IReadOnlyList<int>? targetMonitorIndices, bool manualTrigger)
    {
        if (!await _rotationLock.WaitAsync(0))
        {
            Logger.Info("Rotation already in progress. Skipping.");
            return false;
        }

        _isRotating = true;
        _lastRotationAttempt = DateTime.Now;
        try
        {
            SetStatus("Searching Wallhaven...");

            if (targetMonitorIndices == null || targetMonitorIndices.Count == 0)
            {
                var items = await _wallhavenService.SearchWallpapersAsync(_configService.Config);

                if (items == null || items.Count == 0)
                {
                    SetStatus("Connection failed");
                    ErrorOccurred?.Invoke("Failed to fetch wallpapers from Wallhaven. Retrying next cycle.");
                    ResetCountdown(triggerIfExpired: false);
                    return false;
                }

                var usedSet = new HashSet<string>(_configService.State.UsedWallpaperIds);
                var candidates = items.Where(i => !usedSet.Contains(i.Id)).ToList();

                if (candidates.Count == 0)
                {
                    Logger.Info("All returned items have been used previously. Reusing items...");
                    candidates = items.Where(i => i.Id != _configService.State.CurrentWallpaperId).ToList();
                    if (candidates.Count == 0)
                    {
                        candidates = items;
                    }
                }

                WallhavenItem selectedItem;
                if (_configService.Config.Random)
                {
                    var rand = new Random();
                    selectedItem = candidates[rand.Next(candidates.Count)];
                }
                else
                {
                    selectedItem = candidates[0];
                }

                Logger.Info($"Selected wallpaper: {selectedItem.Id} ({selectedItem.Resolution})");

                SetStatus("Downloading...");
                var downloadedPath = await _wallpaperService.DownloadWallpaperAsync(selectedItem.Id, selectedItem.Path);

                if (string.IsNullOrEmpty(downloadedPath) || !File.Exists(downloadedPath))
                {
                    SetStatus("Download failed");
                    ErrorOccurred?.Invoke($"Failed to download wallpaper {selectedItem.Id}. Retrying next cycle.");
                    ResetCountdown(triggerIfExpired: false);
                    return false;
                }

                SetStatus("Applying wallpaper...");
                bool applied = _wallpaperService.SetDesktopWallpaper(downloadedPath, _configService.Config.MultiMonitorMode);

                if (!applied)
                {
                    SetStatus("Apply failed");
                    ErrorOccurred?.Invoke("Failed to set desktop wallpaper via Windows API.");
                    ResetCountdown(triggerIfExpired: false);
                    return false;
                }

                _configService.State.AddUsedId(selectedItem.Id);
                _configService.State.CurrentWallpaperId = selectedItem.Id;
                _configService.State.CurrentWallpaperPath = downloadedPath;
                _configService.State.CurrentResolution = selectedItem.Resolution;
                _configService.State.LastChanged = DateTime.Now;
                _configService.SaveState();
                _lastRotationAttempt = null;

                _wallpaperService.PruneCache(_configService.Config.MaxCachedWallpapers, GetPreservedWallpaperPaths());

                ResetCountdown(triggerIfExpired: false);
                SetStatus(_configService.State.IsPaused ? "Paused" : "Running");
                WallpaperChanged?.Invoke(selectedItem, downloadedPath);
                Logger.Info($"Wallpaper successfully rotated to {selectedItem.Id}");
                return true;
            }

            // PerMonitor ("Individu") path: fetch distinct wallpapers per monitor
            var cachedPools = new Dictionary<string, List<WallhavenItem>>(StringComparer.OrdinalIgnoreCase);
            var batchPickedIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var targetSet = new HashSet<int>(targetMonitorIndices);

            foreach (var kv in _configService.State.MonitorWallpaperIds)
            {
                if (int.TryParse(kv.Key, out int existingIdx) && !targetSet.Contains(existingIdx) && !string.IsNullOrEmpty(kv.Value))
                {
                    batchPickedIds.Add(kv.Value);
                }
            }

            var usedIds = new HashSet<string>(_configService.State.UsedWallpaperIds, StringComparer.OrdinalIgnoreCase);
            var assignedItems = new List<(int MonitorIndex, WallhavenItem Item)>();
            var randPerMon = new Random();

            foreach (int monitorIdx in targetMonitorIndices)
            {
                string effectiveQuery = _configService.Config.MonitorQueries.TryGetValue(monitorIdx.ToString(), out var customQ) &&
                                        !string.IsNullOrWhiteSpace(customQ)
                    ? customQ.Trim()
                    : _configService.Config.Query;

                if (!cachedPools.TryGetValue(effectiveQuery, out var items))
                {
                    var queryConfig = _configService.Config.Clone();
                    queryConfig.Query = effectiveQuery;
                    items = await _wallhavenService.SearchWallpapersAsync(queryConfig) ?? new List<WallhavenItem>();
                    cachedPools[effectiveQuery] = items;
                }

                if (items.Count == 0) continue;

                var pool = items.Where(i => !usedIds.Contains(i.Id) && !batchPickedIds.Contains(i.Id)).ToList();
                if (pool.Count == 0)
                {
                    pool = items.Where(i => !batchPickedIds.Contains(i.Id)).ToList();
                }
                if (pool.Count == 0)
                {
                    pool = items;
                }

                var chosen = _configService.Config.Random ? pool[randPerMon.Next(pool.Count)] : pool[0];
                batchPickedIds.Add(chosen.Id);
                assignedItems.Add((monitorIdx, chosen));
            }

            if (assignedItems.Count == 0)
            {
                SetStatus("Connection failed");
                ErrorOccurred?.Invoke("Failed to fetch wallpapers from Wallhaven. Retrying next cycle.");
                ResetCountdown(triggerIfExpired: false);
                return false;
            }

            var pathsToApply = new Dictionary<int, string>();
            var appliedRecords = new List<(int MonitorIndex, WallhavenItem Item, string Path)>();
            foreach (var (monitorIdx, item) in assignedItems)
            {
                SetStatus($"Downloading Mon {monitorIdx + 1}...");
                var downloaded = await _wallpaperService.DownloadWallpaperAsync(item.Id, item.Path);
                if (!string.IsNullOrEmpty(downloaded) && File.Exists(downloaded))
                {
                    pathsToApply[monitorIdx] = downloaded;
                    appliedRecords.Add((monitorIdx, item, downloaded));
                }
            }

            if (pathsToApply.Count == 0)
            {
                SetStatus("Download failed");
                ErrorOccurred?.Invoke("Failed to download wallpapers for monitors.");
                ResetCountdown(triggerIfExpired: false);
                return false;
            }

            SetStatus("Applying wallpapers...");
            bool perApplied = _wallpaperService.SetDesktopWallpapersPerMonitor(pathsToApply);
            if (!perApplied)
            {
                SetStatus("Apply failed");
                ErrorOccurred?.Invoke("Failed to apply per-monitor wallpapers via Windows API.");
                ResetCountdown(triggerIfExpired: false);
                return false;
            }

            foreach (var (monitorIdx, item, path) in appliedRecords)
            {
                string key = monitorIdx.ToString();
                _configService.State.AddUsedId(item.Id);
                _configService.State.MonitorWallpaperPaths[key] = path;
                _configService.State.MonitorWallpaperIds[key] = item.Id;
                _configService.State.MonitorResolutions[key] = item.Resolution;

                if (monitorIdx == 0)
                {
                    _configService.State.CurrentWallpaperId = item.Id;
                    _configService.State.CurrentWallpaperPath = path;
                    _configService.State.CurrentResolution = item.Resolution;
                }
            }

            _configService.State.LastChanged = DateTime.Now;
            _configService.SaveState();
            _lastRotationAttempt = null;

            _wallpaperService.PruneCache(_configService.Config.MaxCachedWallpapers, GetPreservedWallpaperPaths());

            ResetCountdown(triggerIfExpired: false);
            SetStatus(_configService.State.IsPaused ? "Paused" : "Running");

            var primaryRecord = appliedRecords.FirstOrDefault(r => r.MonitorIndex == 0);
            if (primaryRecord.Item != null)
            {
                WallpaperChanged?.Invoke(primaryRecord.Item, primaryRecord.Path);
            }
            else
            {
                var first = appliedRecords[0];
                WallpaperChanged?.Invoke(first.Item, _configService.State.CurrentWallpaperPath);
            }
            return true;
        }
        catch (Exception ex)
        {
            Logger.Error("Exception during wallpaper rotation cycle", ex);
            SetStatus("Error");
            ErrorOccurred?.Invoke(ex.Message);
            ResetCountdown(triggerIfExpired: false);
            return false;
        }
        finally
        {
            _isRotating = false;
            _rotationLock.Release();
        }
    }

    private void SetStatus(string status)
    {
        _status = status;
        StatusChanged?.Invoke(status);
    }
}
