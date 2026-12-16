namespace Lcc;

/// Finding the folder a command runs in.
public static class Folders
{
    public static string Home => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    /// "~\code" for a folder under the user's own.
    public static string Short(string path, string? home = null)
    {
        home ??= Home;
        return path.Equals(home, StringComparison.OrdinalIgnoreCase) ? "~" : path.StartsWith(home + "\\", StringComparison.OrdinalIgnoreCase) ? "~" + path[home.Length..] : path;
    }

    /// A full path for what was typed, seen from `folder`. Null when it is not a path.
    public static string? Resolve(string typed, string folder, string? home = null)
    {
        typed = typed.Trim().Trim('"', '\'').Replace('/', '\\');
        if (typed.Length == 0) return folder;
        if (typed == "~" || typed.StartsWith(@"~\")) typed = (home ?? Home) + typed[1..];
        // "D:" alone is the drive's root here, not its current folder.
        if (typed.Length == 2 && typed[1] == ':') typed += "\\";
        try
        {
            var path = Path.GetFullPath(Path.Combine(folder, typed));
            return path.Length > 3 ? path.TrimEnd('\\') : path;
        }
        catch { return null; }
    }

    /// Whether there is such a folder. A network drive that is gone answers only after a
    /// long while, which counts as no.
    public static bool Exists(string path)
    {
        var ask = Task.Run(() => Directory.Exists(path));
        return ask.Wait(1200) && ask.Result;
    }

    /// The path in `cd <path>`, or "~" for `cd` alone. Null for any other command and for
    /// what only the shell can work out.
    public static string? DestinationOfCd(string command)
    {
        var text = command.Trim();
        var word = text.Split(' ', 2)[0].ToLowerInvariant();
        if (word is not ("cd" or "chdir" or "sl" or "set-location")) return null;
        var path = text[word.Length..].Trim();
        if (path.Length == 0) return word == "cd" ? "~" : null;
        bool quoted = path.Length > 1 && path[0] is '"' or '\'' && path[^1] == path[0] && path[1..^1].IndexOf(path[0]) < 0;
        if (path.IndexOfAny(['$', '`', '*', '?', ';', '|', '&', '(', ')', '{', '}', '<', '>', '\n']) >= 0 || path[0] is '-' or '+') return null;
        return quoted ? path[1..^1] : path.Contains(' ') ? null : path;
    }

    /// The folders in a folder, hidden ones left out. Reads the disk.
    public static List<string> Inside(string folder, int limit = 500)
    {
        try
        {
            return new DirectoryInfo(folder).EnumerateDirectories("*", new EnumerationOptions { AttributesToSkip = FileAttributes.Hidden | FileAttributes.System, IgnoreInaccessible = true })
                .Select(item => item.Name).Order(StringComparer.CurrentCultureIgnoreCase).Take(limit).ToList();
        }
        catch { return []; }
    }

    /// Names that start with what is typed, then names that contain it.
    public static List<string> Matching(string typed, IEnumerable<string> names)
    {
        var fits = names.Where(name => name.Contains(typed, StringComparison.OrdinalIgnoreCase)).ToList();
        return [.. fits.Where(name => name.StartsWith(typed, StringComparison.OrdinalIgnoreCase)), .. fits.Where(name => !name.StartsWith(typed, StringComparison.OrdinalIgnoreCase))];
    }
}
