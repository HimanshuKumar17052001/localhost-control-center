using System.Text;

namespace Lcc;

/// Plain text from what a program prints: colors and cursor codes are dropped, a line that
/// is written over in place (a progress bar) is kept as it was last, and only the last
/// lines stay.
public sealed class OutputText
{
    public const int MaxLines = 400;
    const int MaxLineLength = 2000;

    readonly List<string> lines = [];
    readonly StringBuilder current = new();
    bool rewinds;
    State state;

    enum State { Text, Escape, Sequence, String, StringEscape, SkipOne }

    /// Lines dropped from the start.
    public int Dropped { get; private set; }
    public bool IsEmpty => lines.Count == 0 && current.Length == 0;

    public string Text => string.Join("\n", current.Length == 0 ? lines : [.. lines, current.ToString()]);

    /// The last lines, for while it grows.
    public string Tail(int count)
    {
        var all = current.Length == 0 ? lines : [.. lines, current.ToString()];
        return string.Join("\n", all.Skip(Math.Max(0, all.Count - count)));
    }

    public void Append(string text)
    {
        foreach (char c in text)
        {
            switch (state)
            {
                case State.Text: Take(c); break;
                case State.Escape:
                    state = c switch { '[' => State.Sequence, ']' or 'P' or 'X' or '^' or '_' => State.String, '(' or ')' or '#' or ' ' => State.SkipOne, _ => State.Text };
                    break;
                case State.Sequence: if (c is >= '@' and <= '~') state = State.Text; break;
                case State.String: state = c == '\a' ? State.Text : c == '\x1b' ? State.StringEscape : State.String; break;
                case State.StringEscape: state = c == '\\' ? State.Text : State.String; break;
                case State.SkipOne: state = State.Text; break;
            }
        }
    }

    void Take(char c)
    {
        switch (c)
        {
            case '\x1b': state = State.Escape; break;
            case '\n':
                lines.Add(current.ToString());
                current.Clear();
                rewinds = false;
                if (lines.Count > MaxLines) { lines.RemoveAt(0); Dropped++; }
                break;
            case '\r': rewinds = true; break;
            case '\b': if (current.Length > 0) current.Length--; break;
            case '\t': Put("  "); break;
            case < ' ' or '\x7f': break;
            default: Put(c.ToString()); break;
        }
    }

    void Put(string text)
    {
        if (rewinds) { current.Clear(); rewinds = false; }
        if (current.Length < MaxLineLength) current.Append(text);
    }
}
