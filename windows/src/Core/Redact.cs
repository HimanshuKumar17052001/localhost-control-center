using System.Text.RegularExpressions;

namespace Lcc;

/// Hides what looks like a secret in text that is shown. What is copied and run stays as
/// it was typed.
public static partial class Redact
{
    [GeneratedRegex(@"(?i)((?:password|passwd|pwd|secret|token|api[-_]?key|access[-_]?key|client[-_]?secret)[""']?\s*[=:]\s*[""']?)[^\s""'&]+|((?:--?(?:password|token|secret|api-key))[ =])[^\s]+|(bearer\s+)[\w.~+/=-]{8,}|(://[^:/\s@]+:)[^@\s]+(?=@)")]
    private static partial Regex Labeled();
    [GeneratedRegex(@"\b(?:gh[pousr]_\w{20,}|github_pat_\w{20,}|sk-[\w-]{16,}|xox[abprs]-[\w-]{10,}|AKIA[0-9A-Z]{16}|eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]*)")]
    private static partial Regex Known();

    public static string Text(string text) => Known().Replace(Labeled().Replace(text, match => string.Concat(match.Groups.Cast<Group>().Skip(1).Select(group => group.Value)) + "•••"), "•••");

    /// The first line, for a row.
    public static string OneLine(string command)
    {
        var lines = command.Split('\n').Select(line => line.Trim()).Where(line => line.Length > 0).ToList();
        return lines.Count == 0 ? "" : Text(lines[0]) + (lines.Count > 1 ? " …" : "");
    }
}
