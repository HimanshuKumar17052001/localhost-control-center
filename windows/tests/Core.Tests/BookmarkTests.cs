using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// What Run on a bookmark does, without running anything.
[TestClass]
public class BookmarkTests
{
    static RunBox Box() => new(_ => { }, "guard", "pwsh.exe");

    [TestMethod]
    public void ACommandRunsHereUnlessItNeedsATerminalOrMayChangeACluster()
    {
        var box = Box();
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(new Bookmark("npm run dev", "C:\\code\\shop"), box).Way);
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(new Bookmark("kubectl port-forward svc/api 8080:80", "C:\\code"), box).Way, "a port-forward only reads");
        var cluster = BookmarkRuns.Offer(new Bookmark("kubectl delete pod web-1", "C:\\code"), box);
        Assert.AreEqual((BookmarkWay.CopyOnly, BookmarkRuns.ClusterReason), (cluster.Way, cluster.Why));
        Assert.AreEqual(BookmarkWay.CopyOnly, BookmarkRuns.Offer(new Bookmark("npm test\nhelm upgrade api .", "C:\\code"), box).Way, "also on a later line");
        foreach (var (command, program) in new[] { ("ssh build-box", "ssh"), ("vim notes.md", "vim"), ("k9s", "k9s"), ("docker run -it ubuntu", "An interactive docker"), ("python", "python") })
        {
            var offer = BookmarkRuns.Offer(new Bookmark(command, "C:\\code"), box);
            Assert.AreEqual((BookmarkWay.InTerminal, $"{program} needs a real terminal window."), (offer.Way, offer.Why), command);
        }
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(new Bookmark("python manage.py runserver", "C:\\code"), box).Way, "python with a script needs no terminal");
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(new Bookmark("$k = 'kubectl'\nStart-Process -Wait -NoNewWindow $k 'delete pod x'", "C:\\code"), box).Way, "only the shell finds this one (RunTests)");
    }

    [TestMethod]
    public void OnlyTheBookmarksOfThatCommandInThatFolderBecomeCopyOnly()
    {
        List<Bookmark> list = [new("deploy", "C:\\code\\shop"), new("deploy", "C:\\code\\other"), new("npm test", "C:\\code\\shop")];
        var marked = BookmarkRuns.MarkCopyOnly(list, "deploy", "c:\\CODE\\shop")!;
        CollectionAssert.AreEqual((bool[])[true, false, false], marked.Select(item => item.CopyOnly).ToList());
        Assert.IsNull(BookmarkRuns.MarkCopyOnly(marked, "deploy", "C:\\code\\shop"), "nothing new: nothing to save");
        var box = Box();
        Assert.AreEqual(BookmarkWay.CopyOnly, BookmarkRuns.Offer(marked[0], box).Way);
    }

    [TestMethod]
    public void ABookmarkKeepsItsMarkInTheSettingsFile()
    {
        var folder = Directory.CreateTempSubdirectory("lcc bookmarks ").FullName;
        try
        {
            var settings = new Settings(folder);
            settings.Value.Bookmarks.Add(new Bookmark("deploy", "C:\\code") { CopyOnly = true });
            settings.Value.Bookmarks.Add(new Bookmark("npm test", "C:\\code", "Tests"));
            settings.Save();
            var read = new Settings(folder).Value.Bookmarks;
            Assert.AreEqual(2, read.Count);
            Assert.IsTrue(read[0].CopyOnly);
            Assert.AreEqual(("Tests", false), (read[1].Name, read[1].CopyOnly));
            Assert.IsNull(new Settings(folder).Value.Welcomed, "not decided yet");
        }
        finally { Directory.Delete(folder, true); }
    }
}
