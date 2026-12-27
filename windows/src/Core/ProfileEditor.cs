using System.Text;
using System.Text.RegularExpressions;

namespace Lcc;

public enum ProfileStatus
{
    /// There is no such profile yet.
    Missing,
    /// It doesn't mention the hook.
    NotSetUp,
    /// It has the hook's line.
    SetUp,
    /// Lines mention the hook but are not its line: edited, or pasted with curly quotes.
    OtherLine,
    /// The app won't change it, for the reason given.
    Problem,
}

public sealed record ProfileState(ProfileStatus Status, List<int> Lines, string? Problem = null);

/// What went wrong changing a profile, in words for the panel.
public sealed class ProfileException(string message) : Exception(message);

/// Adds the hook's line to a PowerShell profile, or takes it out, only when the user chose
/// to, as ZshrcEditor.swift does for ~/.zshrc: pasting it by hand can go wrong (a chat app
/// turns its quotes curly, the clipboard holds something else). A copy of the file is saved
/// next to it first, the line is never added twice, and the file keeps its encoding (UTF-8
/// with or without a mark, UTF-16, or the ANSI that Windows PowerShell writes) and its line
/// ends. A profile that is a link stays one: the file it points to is changed.
public static partial class ProfileEditor
{
    public const string Marker = "# Localhost Control Center: toasts for long and failed commands";
    /// A larger profile is unusual: something may keep adding to it. Nothing is changed.
    public const long SizeLimit = 1_000_000;

    [GeneratedRegex(@"LocalhostControlCenter[\\/]lcc\.ps1", RegexOptions.IgnoreCase)]
    private static partial Regex Mentions();
    [GeneratedRegex(@"(>>|\bAdd-Content\b|\bac\s|-Append\b)", RegexOptions.IgnoreCase)]
    private static partial Regex Appends();

    /// "line 12" or "lines 3 and 12".
    public static string Describe(List<int> lines) => lines.Count == 1 ? $"line {lines[0]}" : $"lines {string.Join(", ", lines.SkipLast(1))} and {lines[^1]}";

    public static ProfileState State(string path, string line)
    {
        try { return Read(path) is { } file ? Classify(file.Text, path, line) : new ProfileState(ProfileStatus.Missing, []); }
        catch (ProfileException error) { return new ProfileState(ProfileStatus.Problem, [], error.Message); }
    }

    /// Adds the comment and the line at the end, or makes the file with them. With
    /// `replacingOtherLines`, lines that mention the hook are taken out first, which the
    /// user saw. Returns the copy's path, or null when there was no file to copy.
    public static string? Add(string path, string line, bool replacingOtherLines = false, DateTime? now = null)
    {
        if (Read(path) is not { } file)
        {
            var folder = Path.GetDirectoryName(path)!;
            try
            {
                Directory.CreateDirectory(folder);
                // With a mark: Windows PowerShell reads a file without one as ANSI.
                File.WriteAllText(path, Marker + "\r\n" + line + "\r\n", new UTF8Encoding(true));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { throw new ProfileException($"Could not make {Path.GetFileName(path)}: {error.Message}"); }
            return null;
        }
        var kept = file.Text;
        var state = Classify(file.Text, path, line);
        switch (state.Status)
        {
            case ProfileStatus.SetUp: throw new ProfileException($"{Path.GetFileName(path)} has the hook's line already.");
            case ProfileStatus.Problem: throw new ProfileException(state.Problem!);
            case ProfileStatus.OtherLine when !replacingOtherLines: throw new ProfileException($"{Path.GetFileName(path)} {Describe(state.Lines)} mentions the hook but is not its line.");
            case ProfileStatus.OtherLine:
                kept = string.Join('\n', file.Text.Split('\n').Where(item => !Mentions().IsMatch(item) && item.Trim() != Marker));
                break;
        }
        string end = file.Text.Contains("\r\n") || file.Text.Length == 0 ? "\r\n" : "\n";
        var addition = "";
        if (kept.Length > 0 && !kept.EndsWith('\n')) addition += end;
        if (kept.Length > 0) addition += end;
        addition += Marker + end + line + end;
        var backup = Backup(path, file.Bytes, now ?? DateTime.Now);
        if (kept == file.Text) Append(file, addition);
        else Write(file, kept + addition);
        return backup;
    }

    /// Takes out the comment and every copy of the line that starts its line, as the app
    /// writes it, and nothing else. An indented copy may be inside a block the user wrote,
    /// so it stays and the user is told. Returns the copy's path.
    public static string Remove(string path, string line, DateTime? now = null)
    {
        if (Read(path) is not { } file) throw new ProfileException($"{Path.GetFileName(path)} does not have the hook's line.");
        var kept = new List<string>();
        int removed = 0;
        var indented = new List<int>();
        var lines = file.Text.Split('\n');
        for (int i = 0; i < lines.Length; i++)
        {
            var content = lines[i].Trim();
            bool starts = lines[i].Length > 0 && !char.IsWhiteSpace(lines[i][0]);
            if (content == line && !starts) indented.Add(i + 1);
            else if ((content == line || content == Marker) && starts)
            {
                // The blank line written above the comment goes with it.
                if (content == Marker && kept.Count > 0 && kept[^1].Trim().Length == 0) kept.RemoveAt(kept.Count - 1);
                if (content == line) removed++;
                continue;
            }
            kept.Add(lines[i]);
        }
        if (removed == 0)
            throw new ProfileException(indented.Count > 0
                ? $"{Path.GetFileName(path)} has the hook's line indented, {Describe(indented)}, perhaps inside a block, so the app leaves it. Remove it by hand."
                : $"{Path.GetFileName(path)} does not have the hook's line.");
        var backup = Backup(path, file.Bytes, now ?? DateTime.Now);
        Write(file, string.Join('\n', kept));
        return backup;
    }

    /// A file's bytes, its text, and how to write it back the same way.
    sealed record Text_(string Real, byte[] Bytes, string Text, Encoding Encoding, byte[] Mark);

    /// Null when there is no file. Refuses anything but a small text file.
    static Text_? Read(string path)
    {
        var name = Path.GetFileName(path);
        FileInfo real;
        try
        {
            if (Directory.Exists(path)) throw new ProfileException($"{name} is a folder.");
            real = Files.Real(path);
            if (!real.Exists)
            {
                if (new FileInfo(path).LinkTarget is not null) throw new ProfileException($"{name} is a link to a file that does not exist.");
                return null;
            }
            if (real.Length > SizeLimit) throw new ProfileException($"{name} is {real.Length / 1024:N0} KB, far larger than usual, so something may keep adding to it. Check it before setting up the hook.");
            var bytes = File.ReadAllBytes(real.FullName);
            var (encoding, mark) = Kind(bytes);
            var body = bytes.AsSpan(mark.Length);
            if (mark.Length == 0 && body.Contains((byte)0)) throw new ProfileException($"{name} could not be read as text.");
            string text;
            try { text = encoding.GetString(body); }
            catch (DecoderFallbackException) { throw new ProfileException($"{name} could not be read as text."); }
            return new Text_(real.FullName, bytes, text, encoding, mark);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { throw new ProfileException($"Could not read {name}: {error.Message}"); }
    }

    /// From the mark at its start. Without one, UTF-8 if it is valid UTF-8, else the ANSI
    /// that Windows PowerShell 5.1 writes, read byte for byte (Latin-1) so that nothing in it
    /// changes on the way back.
    static (Encoding Encoding, byte[] Mark) Kind(byte[] bytes)
    {
        if (bytes is [0xEF, 0xBB, 0xBF, ..]) return (new UTF8Encoding(false, true), [0xEF, 0xBB, 0xBF]);
        if (bytes is [0xFF, 0xFE, ..]) return (new UnicodeEncoding(false, false, true), [0xFF, 0xFE]);
        if (bytes is [0xFE, 0xFF, ..]) return (new UnicodeEncoding(true, false, true), [0xFE, 0xFF]);
        var utf8 = new UTF8Encoding(false, true);
        try { utf8.GetString(bytes); return (utf8, []); }
        catch (DecoderFallbackException) { return (Encoding.Latin1, []); }
    }

    static ProfileState Classify(string text, string path, string line)
    {
        var lines = text.Split('\n').Select(item => item.TrimEnd('\r')).ToList();
        var name = Path.GetFileName(path);
        var looping = lines.Select((item, index) => (Text: item.Trim(), Number: index + 1))
            .Where(item => !item.Text.StartsWith('#') && Appends().IsMatch(item.Text) && (item.Text.Contains("$profile", StringComparison.OrdinalIgnoreCase) || item.Text.Contains(name, StringComparison.OrdinalIgnoreCase)))
            .Select(item => item.Number).ToList();
        if (looping.Count > 0) return new ProfileState(ProfileStatus.Problem, looping, $"{name} {Describe(looping)} adds text to a profile each time PowerShell starts, which can repeat without end. Remove it before setting up the hook.");
        if (lines.Any(item => item.Trim() == line)) return new ProfileState(ProfileStatus.SetUp, []);
        var other = lines.Select((item, index) => (item, index)).Where(entry => Mentions().IsMatch(entry.item)).Select(entry => entry.index + 1).ToList();
        return other.Count == 0 ? new ProfileState(ProfileStatus.NotSetUp, []) : new ProfileState(ProfileStatus.OtherLine, other);
    }

    /// A copy of the file as it was, byte for byte, next to it.
    static string Backup(string path, byte[] bytes, DateTime now)
    {
        var name = $"{path}.lcc-backup-{now:yyyyMMdd-HHmmss}";
        var candidate = name;
        for (int counter = 2; File.Exists(candidate); counter++) candidate = $"{name}-{counter}";
        try { File.WriteAllBytes(candidate, bytes); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { throw new ProfileException($"The copy of {Path.GetFileName(path)} could not be saved: {error.Message}"); }
        return candidate;
    }

    /// At the end, in its own encoding: the rest of the file stays as it is.
    static void Append(Text_ file, string addition)
    {
        try
        {
            using var stream = new FileStream(file.Real, FileMode.Append, FileAccess.Write);
            stream.Write(file.Encoding.GetBytes(addition));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { throw new ProfileException($"Could not change {Path.GetFileName(file.Real)}: {error.Message}"); }
    }

    /// The whole file in one step, in its own encoding, with its mark.
    static void Write(Text_ file, string text)
    {
        var temporary = file.Real + ".lcc-new";
        try
        {
            File.WriteAllBytes(temporary, [.. file.Mark, .. file.Encoding.GetBytes(text)]);
            // Replace keeps the file's permissions; a move is for where it can't.
            try { File.Replace(temporary, file.Real, null); }
            catch (PlatformNotSupportedException) { File.Move(temporary, file.Real, true); }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            try { File.Delete(temporary); } catch (Exception) { }
            throw new ProfileException($"Could not change {Path.GetFileName(file.Real)}: {error.Message}");
        }
    }
}
