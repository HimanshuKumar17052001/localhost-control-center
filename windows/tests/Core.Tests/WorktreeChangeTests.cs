using System.Diagnostics;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// Making, removing, locking and forgetting worktrees, with the real git in repositories
/// made here. They run on a Mac as well, except what only Windows has.
[TestClass]
public class WorktreeChangeTests
{
    string root = "", shop = "", common = "";

    [TestInitialize]
    public void Prepare()
    {
        root = Directory.CreateTempSubdirectory("lcc changes ").FullName;
        // A Mac's temporary folder is behind a link, and git names the real one.
        if (OperatingSystem.IsMacOS() && root.StartsWith("/var/", StringComparison.Ordinal)) root = "/private" + root;
        shop = Path.Combine(root, "shop");
        Directory.CreateDirectory(shop);
        Git(shop, "init", "-q");
        File.WriteAllText(Path.Combine(shop, ".gitignore"), ".env*\n!.env.example\nnode_modules/\n");
        File.WriteAllText(Path.Combine(shop, "a.txt"), "a\n");
        File.WriteAllText(Path.Combine(shop, ".env.example"), "KEY=\n");
        Git(shop, "add", ".");
        Git(shop, "commit", "-q", "-m", "first");
        common = Worktrees.CommonFolder(shop)!;
    }

    [TestCleanup]
    public void CleanUp()
    {
        // Git marks its objects read-only.
        try
        {
            foreach (var file in new DirectoryInfo(root).EnumerateFiles("*", SearchOption.AllDirectories)) file.Attributes = FileAttributes.Normal;
            Directory.Delete(root, true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    static string Git(string folder, params string[] arguments)
    {
        var start = new ProcessStartInfo("git") { WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var argument in (string[])["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false", .. arguments]) start.ArgumentList.Add(argument);
        using var process = Process.Start(start)!;
        var output = process.StandardOutput.ReadToEnd();
        var error = process.StandardError.ReadToEnd();
        process.WaitForExit();
        Assert.AreEqual(0, process.ExitCode, $"git {string.Join(' ', arguments)}: {error}");
        return output;
    }

    void Commit(string folder, string file, string text, string message)
    {
        File.WriteAllText(Path.Combine(folder, file), text);
        Git(folder, "add", file);
        Git(folder, "commit", "-q", "-m", message);
    }

    Repo Read() => Worktrees.Read(common, true)!;
    Worktree Listed(string path) => Read().Worktrees.Single(item => item.Path == path);

    [TestMethod]
    public void ABranchNameAndTheFolderItGoesIn()
    {
        Assert.AreEqual("feat-Login-page", NewWorktree.Slug("feat/Login page"));
        Assert.AreEqual("Type a branch name.", NewWorktree.Problem(""));
        Assert.AreEqual("A branch name can't start with a dash.", NewWorktree.Problem("-x"));
        Assert.AreEqual("A branch name can't have spaces.", NewWorktree.Problem("a b"));
        Assert.IsNull(NewWorktree.Problem("feat/login"));
        CollectionAssert.AreEqual((string[])["worktree", "add", "--", "F", "b"], NewWorktree.Arguments("b", "F", "main", true, null));
        CollectionAssert.AreEqual((string[])["worktree", "add", "--track", "-b", "b", "--", "F", "origin/b"], NewWorktree.Arguments("b", "F", "main", false, "origin/b"));
        CollectionAssert.AreEqual((string[])["worktree", "add", "--no-track", "-b", "b", "--", "F", "main"], NewWorktree.Arguments("b", "F", "main", false, null));

        Assert.AreEqual(Path.Combine(root, "shop-feat-login"), NewWorktree.Folder("feat/login", Read()), "beside the repository");
        // Beside the others, named the way they are.
        var away = Path.Combine(root, "trees");
        Directory.CreateDirectory(away);
        Git(shop, "worktree", "add", "-q", "-b", "fix", Path.Combine(away, "fix"));
        Assert.AreEqual(Path.Combine(away, "feat-login"), NewWorktree.Folder("feat/login", Read()));
        Git(shop, "worktree", "add", "-q", "-b", "fix2", Path.Combine(away, "shop-fix2"));
        Assert.AreEqual(Path.Combine(away, "shop-feat-login"), NewWorktree.Folder("feat/login", Read()));
    }

    [TestMethod]
    public void MakingOneChecksOutABranchThatIsThere()
    {
        var folder = Path.Combine(root, "shop-feat");
        Assert.IsNull(NewWorktree.Create("feat", folder, "main", common));
        Assert.AreEqual("feat", Listed(folder).Branch);
        Assert.AreEqual($"{Folders.Short(folder)} already exists. Pick another folder.", NewWorktree.Create("other", folder, "main", common));
        Assert.AreEqual("Git does not allow the branch name a..b.", NewWorktree.Create("a..b", Path.Combine(root, "x"), "main", common));
        Assert.IsTrue(NewWorktree.Create("feat", Path.Combine(root, "again"), "main", common)!.Contains("feat", StringComparison.Ordinal), "a branch is in one worktree at a time: git's own words");
        // An existing branch is checked out as it is, not made anew.
        Git(shop, "branch", "old");
        var old = Path.Combine(root, "shop-old");
        Assert.IsNull(NewWorktree.Create("old", old, "feat", common));
        Assert.AreEqual("old", Listed(old).Branch);
        Assert.IsTrue(NewWorktree.Branches(common).Contains("old"));
        Assert.AreEqual(@"Type a full folder path, such as ~\code\shop-feat.", NewWorktree.Create("x", "relative", "main", common));
    }

    [TestMethod]
    public void TheEnvFilesGitIgnoresComeAlong()
    {
        File.WriteAllText(Path.Combine(shop, ".env"), "KEY=1\n");
        Directory.CreateDirectory(Path.Combine(shop, "api"));
        File.WriteAllText(Path.Combine(shop, "api", ".env.local"), "KEY=2\n");
        Directory.CreateDirectory(Path.Combine(shop, "node_modules", "x"));
        File.WriteAllText(Path.Combine(shop, "node_modules", "x", ".env"), "not ours\n");
        CollectionAssert.AreEqual((string[])[".env", "api/.env.local"], WorktreeFiles.ToCopy(shop), "tracked .env.example is in the worktree already");
        var folder = Path.Combine(root, "shop-feat");
        Assert.IsNull(NewWorktree.Create("feat", folder, "main", common));
        File.WriteAllText(Path.Combine(folder, ".env"), "mine\n");
        CollectionAssert.AreEqual(Array.Empty<string>(), WorktreeFiles.Copy([".env", "api/.env.local", "../out"], shop, folder).Where(path => path != "../out").ToList());
        Assert.AreEqual("mine\n", File.ReadAllText(Path.Combine(folder, ".env")), "never over a file that is there");
        Assert.AreEqual("KEY=2\n", File.ReadAllText(Path.Combine(folder, "api", ".env.local")));
        // A .worktreeinclude says which.
        File.WriteAllText(Path.Combine(shop, ".worktreeinclude"), "api/.env.local\n");
        CollectionAssert.AreEqual((string[])["api/.env.local"], WorktreeFiles.ToCopy(shop));
    }

    [TestMethod]
    public void WhatGitStatusSays()
    {
        var status = WorktreeStatus.Parse("# branch.oid abc\n# branch.ab +2 -1\n1 .M N... 100644 100644 100644 a a a.txt\nu UU N... 1 2 3 4 a b c d x.txt\n? new.txt\n! .env\n! node_modules/\n");
        Assert.AreEqual((2, 1, 1, 2, 1, 3), (status.Changed, status.Untracked, status.Conflicts, status.Ahead, status.Behind, status.Uncommitted));
        CollectionAssert.AreEqual((string[])[".env", "node_modules/"], status.Ignored);
        Assert.AreEqual(".env, notes.txt, a, b and 2 more", WorktreeRemoval.IgnoredList(["node_modules/", ".env", "notes.txt", "a", "b", "bin/"]));
        Assert.AreEqual(".env and node_modules", WorktreeRemoval.IgnoredList(["node_modules/", ".env"]));
        Assert.IsNull(WorktreeRemoval.IgnoredList([]));
    }

    [TestMethod]
    public void WhatKeepsOneFromGoing()
    {
        var login = Path.Combine(root, "shop-login");
        Git(shop, "worktree", "add", "-q", "-b", "feat/login", login);
        Assert.AreEqual("This is the repository's own folder, not an extra worktree.", Check(shop).Refusal);

        File.WriteAllText(Path.Combine(login, "b.txt"), "b");
        Assert.AreEqual("feat/login has 1 uncommitted file. Commit or stash it first.", Check(login).Refusal);
        File.Delete(Path.Combine(login, "b.txt"));

        Git(shop, "worktree", "lock", "--reason", "an agent works here", login);
        Assert.AreEqual("an agent works here", Listed(login).LockReason);
        Assert.AreEqual("feat/login is locked (an agent works here). Unlock it first.", Check(login).Refusal);
        Assert.IsNull(WorktreeRemoval.SetLocked(false, login, common));
        Assert.IsNull(Listed(login).LockReason);

        var admin = WorktreeRemoval.AdminFolders(common)[login];
        File.WriteAllText(Path.Combine(admin, "MERGE_HEAD"), "x");
        Assert.AreEqual("feat/login has an unfinished merge. Finish or abort it first.", Check(login).Refusal);
        File.Delete(Path.Combine(admin, "MERGE_HEAD"));

        Assert.AreEqual("Claude Code is running in feat/login. Stop it first.", WorktreeRemoval.Check(login, common, ["Claude Code"]).Removal!.Refusal);

        // Commits on no branch.
        var loose = Path.Combine(root, "shop-loose");
        Git(shop, "worktree", "add", "-q", "--detach", loose);
        Commit(loose, "c.txt", "c", "lost");
        Assert.AreEqual("Its commits are on no branch and would be lost. Make a branch there first: git switch -c name.", Check(loose).Refusal);

        File.WriteAllText(Path.Combine(login, ".env.local"), "KEY=1");
        var removal = Check(login);
        Assert.IsNull(removal.Refusal);
        Assert.AreEqual($"Its folder, {Folders.Short(login)}, moves to the Recycle Bin. The branch feat/login stays, unless you tick the box.\n\nFiles git ignores go with it: .env.local. They are in no commit, so take them out of the Recycle Bin if you still need them.", removal.Explanation());
    }

    Removal Check(string path) => WorktreeRemoval.Check(path, common, []) is { Removal: { } removal } ? removal : throw new AssertFailedException("not checked");

    /// The folder stands in for the Recycle Bin here: it is deleted.
    static string? Away(string folder) { Directory.Delete(folder, true); return null; }

    [TestMethod]
    public void RemovingOneLeavesItsBranchUnlessMainHasItAll()
    {
        var login = Path.Combine(root, "shop-login");
        Git(shop, "worktree", "add", "-q", "-b", "feat/login", login);
        Commit(login, "b.txt", "b\n", "login");
        Assert.IsNull(Check(login).MergedInto);
        Assert.IsNull(WorktreeRemoval.Remove(login, common, [], deletingBranch: true, Away, out var deleted), "the box is never enough alone");
        Assert.IsNull(deleted);
        Assert.IsFalse(Directory.Exists(login));
        Assert.IsTrue(Git(shop, "branch", "--list", "feat/login").Contains("feat/login", StringComparison.Ordinal), "not merged: the branch stays");

        // Squashed into main, as GitHub does it: not an ancestor, the same files.
        var squashed = Path.Combine(root, "shop-squashed");
        Git(shop, "worktree", "add", "-q", "-b", "feat/squashed", squashed);
        Commit(squashed, "c.txt", "c\n", "one");
        Commit(squashed, "c.txt", "c2\n", "two");
        Commit(shop, "c.txt", "c2\n", "feat/squashed (#1)");
        var read = Listed(squashed);
        Assert.AreEqual("main", read.MergedInto, "a squash merge counts");
        var removal = Check(squashed);
        Assert.AreEqual("main", removal.MergedInto);
        Assert.AreEqual($"Its folder, {Folders.Short(squashed)}, moves to the Recycle Bin. The branch feat/squashed stays, unless you tick the box.", removal.Explanation());
        var head = read.Head;
        Assert.IsNull(WorktreeRemoval.Remove(squashed, common, [], deletingBranch: true, Away, out deleted));
        Assert.AreEqual(head, deleted, "its last commit, to make it again");
        Assert.AreEqual("", Git(shop, "branch", "--list", "feat/squashed").Trim());
    }

    [TestMethod]
    public void SquashedAndChangedSinceIsFoundOnlyWhenItMatters()
    {
        Commit(shop, "n.txt", "1\n2\n3\n4\n5\n6\n7\n8\n", "numbers");
        var feat = Path.Combine(root, "shop-feat");
        Git(shop, "worktree", "add", "-q", "-b", "feat", feat);
        Commit(feat, "n.txt", "1\ntwo\n3\n4\n5\n6\n7\n8\n", "feat");
        Commit(shop, "n.txt", "1\ntwo\n3\n4\n5\n6\n7\n8\n", "feat (#1)");
        // Main changed the same file since, elsewhere in it.
        Commit(shop, "n.txt", "1\ntwo\n3\n4\n5\n6\n7\neight\n", "more");
        var check = new MergeCheck(common);
        var head = Listed(feat).Head!;
        Assert.IsNull(check.Merged(head, thorough: false), "the file changed since: cheaply, it can't be told");
        int Objects() => Directory.EnumerateFiles(Path.Combine(common, "objects"), "*", SearchOption.AllDirectories).Count();
        int before = Objects();
        Assert.AreEqual("main", check.Merged(head, thorough: true), "merging it again changes nothing");
        Assert.AreEqual(before, Objects(), "the merge on the side writes nothing into the repository");
        Assert.IsTrue(check.IsMain("main"));
        Commit(feat, "d.txt", "d\n", "new work");
        Assert.IsNull(new MergeCheck(common).Merged(Listed(feat).Head!, thorough: true), "new work is not in main");
    }

    [TestMethod]
    public void FoldersThatAreGoneAreForgottenButNotTheirCommits()
    {
        var (gone, loose) = (Path.Combine(root, "shop-gone"), Path.Combine(root, "shop-loose"));
        Git(shop, "worktree", "add", "-q", "-b", "gone", gone);
        Git(shop, "worktree", "add", "-q", "--detach", loose);
        Commit(loose, "c.txt", "c", "lost");
        Directory.Delete(gone, true);
        Directory.Delete(loose, true);
        Assert.IsTrue(Read().Worktrees.Count(item => item.IsGone) == 2);
        Assert.AreEqual((1, 1), WorktreeRemoval.ForgetGone(common));
        Assert.AreEqual(loose, Read().Worktrees.Single(item => item.IsGone).Path, "its commits are on no branch: it stays");
        Assert.IsTrue(Git(shop, "branch", "--list", "gone").Contains("gone", StringComparison.Ordinal), "no branch is deleted");
    }

    [TestMethod]
    public void EditorsAreFoundWhereTheirInstallersPutThem()
    {
        var code = Path.Combine(root, "VS Code");
        Directory.CreateDirectory(Path.Combine(code, "bin"));
        File.WriteAllText(Path.Combine(code, "bin", "code.cmd"), "");
        File.WriteAllText(Path.Combine(code, "Code.exe"), "");
        var local = Path.Combine(root, "local");
        Directory.CreateDirectory(Path.Combine(local, "Programs", "cursor"));
        File.WriteAllText(Path.Combine(local, "Programs", "cursor", "Cursor.exe"), "");
        var found = Editors.Find($"relative;\"{Path.Combine(code, "bin")}\"", local, Path.Combine(root, "none"));
        CollectionAssert.AreEqual((string[])["VS Code", "Cursor"], found.Select(item => item.Name).ToList());
        Assert.AreEqual(Path.Combine(code, "Code.exe"), found[0].Program);
        Assert.AreEqual(0, Editors.Find("", Path.Combine(root, "none"), Path.Combine(root, "none")).Count);
    }

    [TestMethod]
    public void TheRecycleBinTakesTheFolder()
    {
        if (!OperatingSystem.IsWindows()) Assert.Inconclusive("needs Windows");
        var login = Path.Combine(root, "shop-login");
        Git(shop, "worktree", "add", "-q", "-b", "feat/login", login);
        File.WriteAllText(Path.Combine(login, ".env"), "KEY=1");
        Assert.IsNull(WorktreeRemoval.Remove(login, common, [], false, WorktreeRemoval.Recycle, out _));
        Assert.IsFalse(Directory.Exists(login));
        Assert.IsFalse(Read().Worktrees.Any(item => item.Path == login));
        Assert.AreEqual("This folder is on a network drive, which has no Recycle Bin. Remove it with git.", WorktreeRemoval.WhyNoRecycleBin(@"\\server\share\shop"));
    }

    [TestMethod]
    public void ATerminalInTheFolderKeepsIt()
    {
        if (!OperatingSystem.IsWindows()) Assert.Inconclusive("needs Windows");
        var login = Path.Combine(root, "shop-login");
        Git(shop, "worktree", "add", "-q", "-b", "feat/login", login);
        using var shell = Process.Start(new ProcessStartInfo("cmd.exe", "/c ping -n 30 127.0.0.1 >nul") { WorkingDirectory = login, UseShellExecute = false, CreateNoWindow = true })!;
        try
        {
            var removal = Check(login);
            Assert.IsTrue(removal.HasOpenShell, "cmd sits in it");
            CollectionAssert.Contains(removal.Running, "PING");
            Assert.IsTrue(removal.Refusal!.StartsWith("PING is running in feat/login", StringComparison.OrdinalIgnoreCase), removal.Refusal);
        }
        finally { try { shell.Kill(true); } catch (InvalidOperationException) { } }
    }
}
