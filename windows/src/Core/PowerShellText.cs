using System.Text;

namespace Lcc;

/// Text written into PowerShell code.
public static class PowerShellText
{
    /// In single quotes. PowerShell takes ‘ ’ ‚ ‛ for a ' as well, so each of them is
    /// doubled too: the text ends where it should, whatever it holds.
    public static string Quote(string text)
    {
        var quoted = new StringBuilder(text.Length + 2).Append('\'');
        foreach (char c in text)
        {
            if (c is '\'' or '\u2018' or '\u2019' or '\u201A' or '\u201B') quoted.Append(c);
            quoted.Append(c);
        }
        return quoted.Append('\'').ToString();
    }
}
