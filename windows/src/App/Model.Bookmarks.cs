namespace Lcc.App;

/// Bookmarks run here, in the run box, where they go on while the panel is closed.
sealed partial class Model
{
    /// Run on a bookmark. Returns the run to show; null when it went elsewhere (a terminal
    /// window) or was not run, with the reason in `Notice` or in the run box.
    public Run? RunBookmark(Bookmark bookmark)
    {
        if (!Folders.Exists(bookmark.Folder)) return Say($"Not run: the folder “{Folders.Short(bookmark.Folder)}” is unavailable. Delete the bookmark, or save it again from the run box in another folder.");
        var offer = BookmarkRuns.Offer(bookmark, RunBox);
        switch (offer.Way)
        {
            case BookmarkWay.CopyOnly: return Say(offer.Why!);
            case BookmarkWay.Running: return offer.Run;
            case BookmarkWay.InTerminal: RunInTerminal(bookmark.Command, bookmark.Folder); return null;
        }
        return RunBox.RunHere(bookmark.Command, bookmark.Folder);

        Run? Say(string notice)
        {
            Notice = notice;
            Changed?.Invoke();
            return null;
        }
    }

    public void DeleteBookmark(Bookmark bookmark)
    {
        if (Settings.Value.Bookmarks.Remove(bookmark)) { Settings.Save(); Changed?.Invoke(); }
    }

    /// The shell found that a bookmark's command, behind an alias or a function, may change
    /// a cluster: it is for copying only from now on.
    void ClusterFound(string command, string folder)
    {
        if (BookmarkRuns.MarkCopyOnly(Settings.Value.Bookmarks, command, folder) is not { } list) return;
        Settings.Value.Bookmarks = list;
        Settings.Save();
        Changed?.Invoke();
    }
}
