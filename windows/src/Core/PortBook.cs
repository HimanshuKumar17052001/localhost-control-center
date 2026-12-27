using System.Text.Json;

namespace Lcc;

/// Who last listened on a port, kept after it stopped, so "address already in use" after
/// a crash can be traced back to a project. The command line is kept without secrets.
public sealed record PortHolder(string Program, string? CommandLine, string? Folder, DateTime LastSeen)
{
    /// "shop" for C:\code\shop.
    [System.Text.Json.Serialization.JsonIgnore]
    public string? Project => Folder is { Length: > 3 } folder ? Path.GetFileName(folder.TrimEnd('\\', '/')) is { Length: > 0 } name ? name : null : null;
}

/// The names the user gave ports ("3000 → shop web") and the last holder of each port, in
/// ports.json in the app's folder, as on the Mac (PortBook.swift).
public sealed class PortBook
{
    public const int MaxHistory = 200, MaxName = 60;
    static readonly JsonSerializerOptions Format = new() { WriteIndented = true };

    public sealed class Data
    {
        public Dictionary<int, string> Names { get; set; } = [];
        public Dictionary<int, PortHolder> Holders { get; set; } = [];
    }

    readonly string path;
    /// False while the file could not be read: saving would replace it.
    readonly bool canSave = true;
    public Data Value { get; } = new();

    public PortBook(string folder)
    {
        path = Path.Combine(folder, "ports.json");
        if (!File.Exists(path)) return;
        try { Value = JsonSerializer.Deserialize<Data>(File.ReadAllText(path)) ?? new(); }
        catch (JsonException) { try { File.Copy(path, path + ".unreadable", true); } catch (IOException) { } }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { canSave = false; }
    }

    public string? Name(int port) => Value.Names.GetValueOrDefault(port);

    /// Sets a name, or takes it away with empty text. True when it changed.
    public bool SetName(int port, string text)
    {
        var name = text.Trim().ReplaceLineEndings(" ");
        if (name.Length > MaxName) name = name[..MaxName];
        if (name.Length == 0) return Value.Names.Remove(port);
        if (Value.Names.GetValueOrDefault(port) == name) return false;
        Value.Names[port] = name;
        return true;
    }

    /// Notes who listens now. True when that is worth writing down: a new holder, not only
    /// a later time.
    public bool Record(IEnumerable<Listener> ports, IReadOnlyDictionary<int, string?> folders, DateTime now)
    {
        bool changed = false;
        foreach (var port in ports.Where(port => port.Owner != Owner.System))
        {
            var holder = new PortHolder(port.Program, port.CommandLine is { } line ? Redact.Text(line) : null, folders.GetValueOrDefault(port.Pid), now);
            if (Value.Holders.TryGetValue(port.Port, out var known) && known.Program == holder.Program && known.CommandLine == holder.CommandLine && known.Folder == holder.Folder)
                Value.Holders[port.Port] = known with { LastSeen = now };
            else { Value.Holders[port.Port] = holder; changed = true; }
        }
        if (Value.Holders.Count > MaxHistory)
        {
            foreach (var old in Value.Holders.OrderByDescending(item => item.Value.LastSeen).Skip(MaxHistory).Select(item => item.Key).ToList()) Value.Holders.Remove(old);
            changed = true;
        }
        return changed;
    }

    /// Ports that nobody listens on now, but somebody did within a day, newest first.
    public List<(int Port, PortHolder Holder)> RecentlyFreed(IEnumerable<int> listening, DateTime now, int limit = 5)
    {
        var busy = listening.ToHashSet();
        return Value.Holders.Where(item => !busy.Contains(item.Key) && now - item.Value.LastSeen <= TimeSpan.FromDays(1))
            .OrderByDescending(item => item.Value.LastSeen).Take(limit).Select(item => (item.Key, item.Value)).ToList();
    }

    public void Save() => Snapshot()();

    readonly object gate = new();
    long taken, written;

    /// What is to be written, taken now, on the thread that changes the book; the writing
    /// can then go elsewhere, while the book changes on.
    public Action Snapshot()
    {
        if (!canSave) return () => { };
        var bytes = JsonSerializer.SerializeToUtf8Bytes(Value, Format);
        long number = Interlocked.Increment(ref taken);
        return () =>
        {
            // Writers may finish in any order: an older copy never replaces a newer one.
            lock (gate)
            try
            {
                if (number < written) return;
                written = number;
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                // Written beside it and moved, so a crash leaves the old one whole.
                using (var file = File.Create(path + ".new"))
                {
                    file.Write(bytes);
                    file.Flush(true);
                }
                File.Move(path + ".new", path, true);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        };
    }
}
