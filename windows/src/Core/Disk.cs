using System.Diagnostics;
using System.Text.Json;

namespace Lcc;

/// Free space of the drive Windows is on.
public sealed record DiskSpace(long Total, long Available)
{
    public double FreeFraction => Total > 0 ? Math.Clamp((double)Available / Total, 0, 1) : 1;
    /// Rounded down, so 9.9% free reads 9% and never 10% while under 10%.
    public int PercentFree => (int)Math.Floor(FreeFraction * 100);
    public string PercentLabel => $"{PercentFree}%";

    /// In the units Explorer shows: "12.4 GB", "940 MB", "476 GB".
    public static string Bytes(long bytes)
    {
        double value = Math.Max(bytes, 0);
        const double GB = 1024d * 1024 * 1024, TB = GB * 1024;
        if (value >= TB) return $"{value / TB:0.0} TB";
        if (value >= 100 * GB) return $"{value / GB:0} GB";
        if (value >= GB) return $"{value / GB:0.0} GB";
        return $"{value / (1024 * 1024):0} MB";
    }

    /// The system drive, or null when Windows doesn't answer: an unreadable value never
    /// raises a toast.
    public static DiskSpace? Read(string? root = null)
    {
        try
        {
            var drive = new DriveInfo(root ?? Path.GetPathRoot(Environment.SystemDirectory) ?? "C:\\");
            return drive.IsReady && drive.TotalSize > 0 ? new DiskSpace(drive.TotalSize, drive.AvailableFreeSpace) : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException) { return null; }
    }
}

/// Once per dip, as on the Mac (DiskSpace.swift): the warning starts under 10% free and ends
/// only over 15%, so hovering about 10% never repeats it. Hide for today hides it until
/// midnight; the dip itself goes on. Kept in disk.json, with whether to warn at all.
public sealed class DiskWatch
{
    public const double WarnBelow = 0.10, RearmAbove = 0.15;
    static readonly JsonSerializerOptions Format = new() { WriteIndented = true };

    public sealed class Data
    {
        public bool Warns { get; set; } = true;
        public bool IsLow { get; set; }
        public DateTime? HiddenUntil { get; set; }
    }

    readonly string? path;
    readonly double warnBelow, rearmAbove;
    public Data Value { get; } = new();

    /// Without a folder, nothing is kept (for tests). `warnBelow` other than 10% is for
    /// trying the warning on a disk that isn't full (LCC_DISK_WARN_BELOW=0.99).
    public DiskWatch(string? folder = null, double warnBelow = WarnBelow)
    {
        this.warnBelow = warnBelow is > 0 and < 1 ? warnBelow : WarnBelow;
        rearmAbove = Math.Max(RearmAbove, Math.Min(this.warnBelow + 0.05, 1));
        if (folder is null) return;
        path = Path.Combine(folder, "disk.json");
        try { if (File.Exists(path)) Value = JsonSerializer.Deserialize<Data>(File.ReadAllText(path)) ?? new(); }
        catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException) { }
    }

    /// True when this reading starts a dip: the one toast for it.
    public bool Ingest(DiskSpace? space)
    {
        if (space is not { Total: > 0 }) return false;
        if (!Value.IsLow)
        {
            if (space.FreeFraction >= warnBelow) return false;
            Value.IsLow = true;
            Save();
            return true;
        }
        if (space.FreeFraction > rearmAbove)
        {
            (Value.IsLow, Value.HiddenUntil) = (false, null);
            Save();
        }
        return false;
    }

    /// Until the next midnight, here.
    public void HideForToday(DateTime nowLocal)
    {
        Value.HiddenUntil = nowLocal.Date.AddDays(1);
        Save();
    }

    /// The section and the percent on the bar show.
    public bool Shows(DateTime nowLocal) => Value.Warns && Value.IsLow && (Value.HiddenUntil is not { } until || nowLocal >= until);

    public void SetWarns(bool warns)
    {
        Value.Warns = warns;
        Save();
    }

    void Save()
    {
        if (path is null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path + ".new", JsonSerializer.Serialize(Value, Format));
            File.Move(path + ".new", path, true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}

/// A developer folder that may be what fills the disk.
public sealed record DiskFolder(string Id, string Title, string Path, long Bytes)
{
    public string SizeLabel => DiskSpace.Bytes(Bytes);
}

/// Sizes a short list of known developer folders. It only reads sizes: nothing is ever
/// deleted or moved.
public static class DiskScan
{
    public const long Minimum = 1L << 30;
    public const int MaxRows = 5;

    /// The folders to size: package caches, Docker Desktop's disk, the temporary files, and
    /// node_modules of the repositories the app knows (git's folders, as Settings keeps them).
    public static List<(string Id, string Title, string Path)> Candidates(string home, string localAppData, IEnumerable<string> repos)
    {
        var list = new List<(string, string, string)>
        {
            ("nuget", "NuGet packages", Path.Combine(home, ".nuget", "packages")),
            ("npm", "npm cache", Path.Combine(localAppData, "npm-cache")),
            ("pip", "pip cache", Path.Combine(localAppData, "pip", "Cache")),
            ("gradle", "Gradle caches", Path.Combine(home, ".gradle", "caches")),
            ("maven", "Maven repository", Path.Combine(home, ".m2", "repository")),
            ("cargo", "Cargo registry", Path.Combine(home, ".cargo", "registry")),
            ("docker", "Docker Desktop's disk", Path.Combine(localAppData, "Docker", "wsl")),
            ("temp", "Temporary files", Path.Combine(localAppData, "Temp")),
        };
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var common in repos)
        {
            // C:\code\shop\.git is the repository at C:\code\shop.
            var trimmed = common.TrimEnd('\\', '/');
            var root = Path.GetFileName(trimmed).Equals(".git", StringComparison.OrdinalIgnoreCase) ? Path.GetDirectoryName(trimmed) : null;
            if (root is null || !seen.Add(root)) continue;
            list.Add(("node_modules:" + root, $"node_modules in {Path.GetFileName(root)}", Path.Combine(root, "node_modules")));
        }
        return list;
    }

    /// The five largest over 1 GB, largest first.
    public static List<DiskFolder> Rows(IEnumerable<DiskFolder> sized) => sized.Where(folder => folder.Bytes > Minimum).OrderByDescending(folder => folder.Bytes).Take(MaxRows).ToList();

    /// What the files under `path` take, without following links or junctions (a pnpm
    /// store would count twice) and without OneDrive's files that are only online. Null
    /// when it isn't there, or when `stop` says so or `limit` is up.
    public static long? Size(string path, Func<bool> stop, TimeSpan limit, int maxEntries = 2_000_000)
    {
        if (!Directory.Exists(path)) return File.Exists(path) ? new FileInfo(path).Length : null;
        var clock = Stopwatch.StartNew();
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Offline, ReturnSpecialDirectories = false };
        long total = 0;
        int count = 0;
        try
        {
            foreach (var file in new DirectoryInfo(path).EnumerateFiles("*", options))
            {
                if (++count % 2048 == 0 && (stop() || clock.Elapsed > limit)) return null;
                if (count > maxEntries) return null;
                total += file.Length;
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or DirectoryNotFoundException) { }
        return total;
    }

    /// Sizes every candidate, one after another, off the window's thread. Null when it was
    /// stopped; the folders that took too long are left out.
    public static List<DiskFolder>? Sizes(IEnumerable<(string Id, string Title, string Path)> candidates, Func<bool> stop, TimeSpan each)
    {
        var sized = new List<DiskFolder>();
        foreach (var (id, title, path) in candidates)
        {
            if (stop()) return null;
            if (Size(path, stop, each) is { } bytes) sized.Add(new DiskFolder(id, title, path, bytes));
        }
        return stop() ? null : Rows(sized);
    }

    /// Explorer with the folder selected in its parent.
    public static void Show(string path)
    {
        try { Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = true })?.Dispose(); }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException) { }
    }
}
