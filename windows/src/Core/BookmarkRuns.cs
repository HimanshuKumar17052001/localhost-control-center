namespace Lcc;

public enum BookmarkWay
{
    /// It may change a cluster: copy it and check the context first.
    CopyOnly,
    /// It runs in the run box now.
    Running,
    /// A program that needs a real terminal: a new terminal window.
    InTerminal,
    /// In the run box, where it goes on while the panel is closed.
    Here,
}

/// What Run on a bookmark does. `Why` is for a person; `Run` is the one that runs.
public sealed record BookmarkOffer(BookmarkWay Way, string? Why = null, Run? Run = null);

/// Bookmarks run in the app's run box, as on the Mac: no terminal window opens, and a dev
/// server or a port-forward goes on when the panel closes. Only a program that needs a
/// real terminal opens one.
public static class BookmarkRuns
{
    public const string ClusterReason = "It may change a cluster. Copy it and check the context in your terminal first.";

    public static BookmarkOffer Offer(Bookmark bookmark, RunBox box)
    {
        if (bookmark.CopyOnly || ClusterRule.TextChanges(bookmark.Command)) return new(BookmarkWay.CopyOnly, ClusterReason);
        if (box.RunningOf(bookmark.Command, bookmark.Folder) is { } run) return new(BookmarkWay.Running, null, run);
        if (RunBox.Interactive(bookmark.Command) is { } program) return new(BookmarkWay.InTerminal, $"{program} needs a real terminal window.");
        return new(BookmarkWay.Here);
    }

    /// The bookmarks of a command that the shell found changing a cluster, from now on for
    /// copying only. Null when none was not already.
    public static List<Bookmark>? MarkCopyOnly(List<Bookmark> bookmarks, string command, string folder)
    {
        bool changed = false;
        var list = bookmarks.Select(item =>
        {
            if (item.CopyOnly || RunBox.Clean(item.Command) != command || !item.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase)) return item;
            changed = true;
            return item with { CopyOnly = true };
        }).ToList();
        return changed ? list : null;
    }
}
