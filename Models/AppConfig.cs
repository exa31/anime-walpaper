using System.Collections.Generic;
using System.Text.Json.Serialization;

namespace AnimeWallpaper.Models;

public class AppConfig
{
    [JsonPropertyName("wallhavenApiKey")]
    public string WallhavenApiKey { get; set; } = string.Empty;

    [JsonPropertyName("query")]
    public string Query { get; set; } = "anime";

    [JsonPropertyName("intervalMinutes")]
    public int IntervalMinutes { get; set; } = 30;

    [JsonPropertyName("minimumWidth")]
    public int MinimumWidth { get; set; } = 1920;

    [JsonPropertyName("minimumHeight")]
    public int MinimumHeight { get; set; } = 1080;

    [JsonPropertyName("sfwOnly")]
    public bool SfwOnly { get; set; } = true;

    [JsonPropertyName("random")]
    public bool Random { get; set; } = true;

    [JsonPropertyName("startWithWindows")]
    public bool StartWithWindows { get; set; } = true;

    [JsonPropertyName("maxCachedWallpapers")]
    public int MaxCachedWallpapers { get; set; } = 20;

    [JsonPropertyName("showNotifications")]
    public bool ShowNotifications { get; set; } = true;

    [JsonPropertyName("multiMonitorMode")]
    public string MultiMonitorMode { get; set; } = "Span"; // "Span", "PerMonitor", "Duplicate", "PrimaryOnly"

    [JsonPropertyName("monitorQueries")]
    public Dictionary<string, string> MonitorQueries { get; set; } = new();

    public AppConfig Clone()
    {
        var copy = (AppConfig)MemberwiseClone();
        copy.MonitorQueries = new Dictionary<string, string>(MonitorQueries);
        return copy;
    }
}
