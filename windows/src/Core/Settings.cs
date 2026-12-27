using System.Text.Json;

namespace Lcc;

/// A command saved to run again, with its folder.
public sealed record Bookmark(string Command, string Folder, string? Name = null)
{
    /// The run box's shell found that it may change a cluster (behind an alias, say): from
    /// then on it is for copying only.
    public bool CopyOnly { get; init; }
}

/// What the app remembers, in one file that only holds what the user chose.
public sealed class Settings
{
    static readonly JsonSerializerOptions Format = new() { WriteIndented = true };

    public sealed class Data
    {
        public Place Place { get; set; } = Place.Home;
        public List<Bookmark> Bookmarks { get; set; } = [];
        public List<string> Folded { get; set; } = [];
        /// kubectl contexts the user marked as production.
        public List<string> Production { get; set; } = [];
        /// Git's folders of the repositories commands ran in, the latest first.
        public List<string> Repos { get; set; } = [];
        public bool UpdatesItself { get; set; } = true;
        /// Ctrl+Alt+Shift+L opens the panel from any program.
        public bool PanelKey { get; set; } = true;
        /// A version that did not work here: it waits to be asked for.
        public string? SkippedVersion { get; set; }
        /// The welcome was closed, or this is not a new install: it doesn't come back. Null
        /// until the first start decided it.
        public bool? Welcomed { get; set; }
    }

    readonly string path;
    /// False while the file could not be read: saving would replace it.
    readonly bool canSave = true;
    public Data Value { get; } = new();
    /// Nothing of the app's was here: a new install, or a test's own folder.
    public bool IsNew { get; }

    public Settings(string folder)
    {
        path = Path.Combine(folder, "settings.json");
        if (!File.Exists(path)) { IsNew = true; return; }
        try { Value = JsonSerializer.Deserialize<Data>(File.ReadAllText(path)) ?? new(); }
        catch (JsonException) { File.Copy(path, path + ".unreadable", true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { canSave = false; }
    }

    public void Save()
    {
        if (!canSave) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            // Written beside it and moved, so a crash leaves the old one whole.
            using (var file = File.Create(path + ".new"))
            {
                JsonSerializer.Serialize(file, Value, Format);
                file.Flush(true);
            }
            File.Move(path + ".new", path, true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public bool IsBookmarked(string command, string folder) => Value.Bookmarks.Any(item => item.Command == command && item.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase));
}
