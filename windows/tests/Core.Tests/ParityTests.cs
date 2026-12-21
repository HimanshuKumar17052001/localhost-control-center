using System.Diagnostics;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// The kubectl context and the AWS profile, read from made-up files.
[TestClass]
public class ContextTests
{
    const string Config = """
        apiVersion: v1
        clusters:
        - cluster:
            server: https://example.invalid
          name: shop-staging
        contexts:
        - context:
            cluster: shop-staging
            namespace: payments
            user: someone
          name: arn:aws:eks:eu-west-1:111122223333:cluster/shop-staging
        - name: "kind-dev"
          context:
            cluster: kind-dev
        # a comment
        current-context: arn:aws:eks:eu-west-1:111122223333:cluster/shop-staging # the one in use
        users:
        - name: someone
          user:
            token: not-kept
        """;

    [TestMethod]
    public void TheCurrentContextAndItsNamespace()
    {
        var config = Kube.Parse(Config);
        Assert.AreEqual(2, config.Contexts.Count);
        var current = config.CurrentContext!;
        Assert.AreEqual("shop-staging", current.ShortName);
        Assert.AreEqual("payments", current.EffectiveNamespace);
        Assert.AreEqual("default", config.Contexts[1].EffectiveNamespace);
        Assert.AreEqual("kind-dev", config.Contexts[1].Name);
        Assert.IsNull(Kube.Parse("contexts: []\ncurrent-context: \"\"\n").CurrentContext);
        Assert.AreEqual("gone", Kube.Parse("current-context: gone\n").CurrentContext!.Name, "named but not listed");
    }

    [TestMethod]
    public void SeveralFilesAsKubectlMergesThem()
    {
        var first = Kube.Parse("contexts:\n- name: a\n  context:\n    namespace: one\n");
        var second = Kube.Parse("current-context: a\ncontexts:\n- name: a\n  context:\n    namespace: two\n- name: b\n");
        var merged = Kube.Merge([first, second]);
        Assert.AreEqual("a", merged.Current);
        Assert.AreEqual("one", merged.CurrentContext!.Namespace, "the first definition wins");
        Assert.AreEqual(2, merged.Contexts.Count);
        CollectionAssert.AreEqual((string[])[@"C:\k\a", @"D:\b c"], Kube.Paths(@"C:\k\a; ""D:\b c"";", @"C:\Users\me"));
        CollectionAssert.AreEqual((string[])[@"C:\Users\me\.kube\config"], Kube.Paths(null, @"C:\Users\me"));
        var folder = Directory.CreateTempSubdirectory("lcc kube ").FullName;
        try
        {
            File.WriteAllText(Path.Combine(folder, "config"), Config);
            Assert.AreEqual("shop-staging", Kube.Current([Path.Combine(folder, "missing"), Path.Combine(folder, "config")])!.ShortName);
            Assert.IsNull(Kube.Current([Path.Combine(folder, "missing")]));
        }
        finally { Directory.Delete(folder, true); }
    }

    /// A kubeconfig that is a link: its own time and size never change, the file's do.
    [TestMethod]
    public void ALinkedKubeconfigIsReadAgainWhenItsFileChanges()
    {
        var folder = Directory.CreateTempSubdirectory("lcc link ").FullName;
        try
        {
            var (target, link) = (Path.Combine(folder, "real-config"), Path.Combine(folder, "config"));
            File.WriteAllText(target, "current-context: aaaa\n");
            try { File.CreateSymbolicLink(link, target); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Assert.Inconclusive($"no links here: {error.Message}"); }
            Assert.AreEqual("aaaa", Kube.Current([link])!.Name);
            File.WriteAllText(target, "current-context: bbbb\n");
            File.SetLastWriteTimeUtc(target, DateTime.UtcNow.AddMinutes(1));
            Assert.AreEqual("bbbb", Kube.Current([link])!.Name, "as kubectl config use-context leaves it");
            Assert.AreEqual(target, Files.Real(link).FullName, true);
            File.WriteAllText(target, new string('#', 1024 * 1024 + 10));
            File.SetLastWriteTimeUtc(target, DateTime.UtcNow.AddMinutes(2));
            Assert.IsNull(Files.Small(link, 1024 * 1024), "a link doesn't get around the size limit");
        }
        finally { Directory.Delete(folder, true); }
    }

    [TestMethod]
    public void TheClusterPartOfAName()
    {
        foreach (var (name, cluster) in new[] { ("gke_proj_europe-west1_main", "main"), ("minikube", "minikube"), ("arn:aws:eks:ap-south-1:123456789012:cluster/prod-eks", "prod-eks"),
            ("teleport.example.com-prod-eks", "prod-eks"), ("teleport.example.com-prod", "prod"), ("kind-dev", "kind-dev"), ("docker-desktop", "docker-desktop"), ("my.cluster.local", "my.cluster.local"), ("k3s.v1-2", "k3s.v1-2") })
            Assert.AreEqual(cluster, Kube.ShortName(name), name);
    }

    static readonly DateTime Now = new(2030, 1, 2, 10, 0, 0, DateTimeKind.Utc);

    [TestMethod]
    public void AnSsoProfileAndItsToken()
    {
        var config = Aws.ParseConfig("""
            [default]
            region = eu-west-1
            [profile shop-dev]
            sso_session = work
            sso_account_id = 111122223333
            [sso-session work]
            sso_start_url = https://example.awsapps.com/start/
            """);
        var token = Aws.ParseSsoToken("""{"startUrl": "https://example.awsapps.com/start", "expiresAt": "2030-01-02T10:42:00Z", "accessToken": "not-kept"}""");
        Assert.IsNotNull(token);
        var status = Aws.Status("shop-dev", config, new(), [token], [])!;
        Assert.AreEqual(AwsKind.Sso, status.Kind);
        Assert.AreEqual("42m left", status.Remaining(Now));
        Assert.AreEqual("eu-west-1", status.Region, "the default profile's");
        Assert.AreEqual("SSO · account 1111 2222 3333 · eu-west-1", status.Detail);
        Assert.AreEqual("aws sso login --profile shop-dev", status.LoginCommand);
        Assert.AreEqual("aws sso login --profile 'team dev'", (status with { Profile = "team dev" }).LoginCommand, "quoted for PowerShell");
        Assert.AreEqual("aws sso login --profile 'it''s; rm x'", (status with { Profile = "it's; rm x" }).LoginCommand);
        Assert.AreEqual("expired", Aws.Status("shop-dev", config, new(), [], [])!.Remaining(Now), "never signed in");
        Assert.IsNull(Aws.Status("nowhere", config, new(), [], []));
    }

    [TestMethod]
    public void RolesSessionKeysAndKeys()
    {
        var config = Aws.ParseConfig("[profile ops]\nrole_arn = arn:aws:iam::999988887777:role/team/Ops\nsource_profile = default\n");
        var role = Aws.ParseCachedRole("""{"Credentials": {"AccessKeyId": "x", "SecretAccessKey": "y", "Expiration": "2030-01-02T11:05:00+00:00"}, "AssumedRoleUser": {"Arn": "arn:aws:sts::999988887777:assumed-role/Ops/me"}}""");
        var status = Aws.Status("ops", config, new(), [], [role!])!;
        Assert.AreEqual((AwsKind.Role, "Ops", "999988887777", "1h 5m left"), (status.Kind, status.Role, status.Account, status.Remaining(Now)));
        var credentials = Aws.ParseCredentials("""
            [temp]
            aws_access_key_id = ASIAY34FZKBOKMUTVV7A
            aws_secret_access_key = not-kept
            aws_session_token = not-kept
            x_security_token_expires = 2030-01-02T10:30:00Z
            [long]
            aws_access_key_id = AKIAIOSFODNN7EXAMPLE
            """);
        var temp = Aws.Status("temp", new(), credentials, [], [])!;
        Assert.AreEqual((AwsKind.SessionKeys, "30m left", "609629065308"), (temp.Kind, temp.Remaining(Now), temp.Account));
        var keys = Aws.Status("long", new(), credentials, [], [])!;
        Assert.AreEqual((AwsKind.Keys, false), (keys.Kind, keys.IsTemporary));
        Assert.IsNull(keys.Remaining(Now), "long-lived keys don't run out");
        Assert.IsNull(Aws.ParseSsoToken("not json"));
        Assert.IsNull(Aws.ParseCachedRole("""{"Credentials": {}}"""));
        Assert.AreEqual(new DateTime(2030, 1, 2, 10, 0, 0, DateTimeKind.Utc), Aws.ParseDate("2030-01-02 10:00:00 UTC"));
    }

    /// Keys, tokens and commands are read past: only names, regions and times are kept.
    [TestMethod]
    public void NoSecretIsKept()
    {
        const string credentials = "[temp]\naws_access_key_id = ASIAY34FZKBOKMUTVV7A\naws_secret_access_key = SECRET-ONE\naws_session_token = SECRET-TWO\nregion = eu-west-1\n";
        var sections = Aws.Sections(credentials, Aws.CredentialKeys, new HashSet<string> { "aws_session_token" });
        var values = sections.SelectMany(section => section.Values).ToList();
        Assert.IsFalse(values.Any(pair => pair.Value.Contains("SECRET")), string.Join(", ", values));
        Assert.IsFalse(values.Any(pair => pair.Key == "aws_secret_access_key"));
        Assert.AreEqual("", sections[0].Values["aws_session_token"], "only that it is there");
        var config = Aws.Sections("[profile p]\ncredential_process = vault read SECRET-THREE\nregion = x\n", Aws.ConfigKeys, new HashSet<string> { "credential_process" });
        Assert.AreEqual("", config[0].Values["credential_process"]);
        var json = """{"accessToken": "SECRET-FOUR", "startUrl": "https://x", "nested": {"startUrl": "no"}, "expiresAt": "2030-01-01T00:00:00Z", "list": ["SECRET-FIVE"]}""";
        var picked = Aws.Pick(System.Text.Encoding.UTF8.GetBytes(json), "startUrl", "expiresAt");
        CollectionAssert.AreEquivalent((string[])["startUrl", "expiresAt"], picked.Keys.ToArray());
        Assert.AreEqual("https://x", picked["startUrl"], "not the nested one");
    }

    [TestMethod]
    public void AFileIsReadAgainOnlyWhenItChanges()
    {
        var folder = Directory.CreateTempSubdirectory("lcc aws again ").FullName;
        try
        {
            var path = Path.Combine(folder, "config");
            var variables = new Dictionary<string, string> { ["AWS_PROFILE"] = "p", ["AWS_CONFIG_FILE"] = path };
            File.WriteAllText(path, "[profile p]\nregion = aa-one-1\n");
            var written = File.GetLastWriteTimeUtc(path);
            Assert.AreEqual("aa-one-1", Aws.Read(folder, name => variables.GetValueOrDefault(name))!.Region);
            File.WriteAllText(path, "[profile p]\nregion = bb-two-2\n");
            File.SetLastWriteTimeUtc(path, written);
            Assert.AreEqual("aa-one-1", Aws.Read(folder, name => variables.GetValueOrDefault(name))!.Region, "the same time and size: not read again");
            File.SetLastWriteTimeUtc(path, written.AddSeconds(5));
            Assert.AreEqual("bb-two-2", Aws.Read(folder, name => variables.GetValueOrDefault(name))!.Region);
        }
        finally { Directory.Delete(folder, true); }
    }

    [TestMethod]
    public void AnAccountFromAKeyIdOrAnArn()
    {
        Assert.AreEqual("609629065308", Aws.AccountFromKeyId("ASIAY34FZKBOKMUTVV7A"));
        foreach (var id in (string[])["AKIAIOSFODNN7EXAMPLE", "AKIA123", "XXXXY34FZKBOKMUTVV7A", "ASIAY34FZKBOKMUTVV7!"]) Assert.IsNull(Aws.AccountFromKeyId(id), id);
        Assert.AreEqual("999988887777", Aws.AccountFromArn("arn:aws:iam::999988887777:role/team/Ops"));
        Assert.IsNull(Aws.AccountFromArn("arn:aws:s3:::bucket"));
        Assert.AreEqual("6096 2906 5308", Aws.Grouped("609629065308"));
    }

    [TestMethod]
    public void TheProfileComesFromTheFilesTheVariablesName()
    {
        var folder = Directory.CreateTempSubdirectory("lcc aws ").FullName;
        try
        {
            File.WriteAllText(Path.Combine(folder, "config"), "[profile shop-dev]\nregion = eu-central-1\n");
            File.WriteAllText(Path.Combine(folder, "credentials"), "[shop-dev]\naws_session_token = not-kept\nexpiration = 2099-01-01T00:00:00Z\n");
            var variables = new Dictionary<string, string> { ["AWS_PROFILE"] = "shop-dev", ["AWS_CONFIG_FILE"] = Path.Combine(folder, "config"), ["AWS_SHARED_CREDENTIALS_FILE"] = Path.Combine(folder, "credentials") };
            var status = Aws.Read(Path.Combine(folder, "home"), name => variables.GetValueOrDefault(name))!;
            Assert.AreEqual(("shop-dev", AwsKind.SessionKeys, "eu-central-1"), (status.Profile, status.Kind, status.Region));
            Assert.IsNull(Aws.Read(Path.Combine(folder, "home"), _ => null), "no default profile anywhere");
        }
        finally { Directory.Delete(folder, true); }
    }
}

/// Worktrees of a real repository, made here with the real git.
[TestClass]
public class WorktreeTests
{
    [TestMethod]
    public void ThePorcelainList()
    {
        var list = Worktrees.ParseList("worktree C:/code/shop\nHEAD abc\nbranch refs/heads/main\n\nworktree C:/code/shop-login\nHEAD def\nbranch refs/heads/feat/login\nlocked\n\nworktree C:/code/old\nHEAD 123\ndetached\nprunable gitdir file points to non-existent location\n");
        Assert.AreEqual(3, list.Count);
        Assert.AreEqual((true, "main", @"C:\code\shop"), (list[0].IsMain, list[0].Branch, list[0].Path));
        Assert.AreEqual(("feat/login", "feat/login"), (list[1].Branch, list[1].Title));
        Assert.IsNull(list[2].Branch);
        Assert.AreEqual(("old", true), (list[2].Title, list[2].IsGone));
        Assert.AreEqual(3, Worktrees.CountChanges(" M a.txt\0R  new.txt\0old.txt\0?? b c.txt\0"));
        Assert.AreEqual(0, Worktrees.CountChanges(""));
    }

    static void Git(string folder, params string[] arguments)
    {
        var start = new ProcessStartInfo("git") { WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var argument in (string[])["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false", .. arguments]) start.ArgumentList.Add(argument);
        using var process = Process.Start(start)!;
        var error = process.StandardError.ReadToEnd();
        process.WaitForExit();
        Assert.AreEqual(0, process.ExitCode, $"git {string.Join(' ', arguments)}: {error}");
    }

    /// Windows would look beside the app and in the current folder first.
    [TestMethod]
    public void GitIsFoundOnlyInFoldersWrittenInFull()
    {
        var full = Directory.CreateTempSubdirectory("lcc git path ").FullName;
        var relative = "lcc-relative-" + Guid.NewGuid().ToString("N")[..8];
        try
        {
            Directory.CreateDirectory(relative);
            File.WriteAllText(Path.Combine(relative, "git.exe"), "");
            File.WriteAllText(Path.Combine(full, "git.exe"), "");
            Assert.AreEqual(Path.Combine(full, "git.exe"), Worktrees.FindGit($@"{relative};.\{relative};""{full}""", null));
            Assert.IsNull(Worktrees.FindGit($@"{relative};.\{relative};C:", null));
            Directory.CreateDirectory(Path.Combine(full, "Git", "cmd"));
            File.WriteAllText(Path.Combine(full, "Git", "cmd", "git.exe"), "");
            Assert.AreEqual(Path.Combine(full, "Git", "cmd", "git.exe"), Worktrees.FindGit(relative, full), "where Git for Windows puts it");
        }
        finally { Directory.Delete(relative, true); Directory.Delete(full, true); }
    }

    [TestMethod]
    public void WhatIsChangedAndWhatIsMerged()
    {
        var root = Directory.CreateTempSubdirectory("lcc git ").FullName;
        var shop = Path.Combine(root, "shop");
        try
        {
            Directory.CreateDirectory(shop);
            Git(shop, "init", "-q");
            File.WriteAllText(Path.Combine(shop, "a.txt"), "a");
            Git(shop, "add", "a.txt");
            Git(shop, "commit", "-q", "-m", "first");
            // Merged: work that is in main now.
            Git(shop, "switch", "-q", "-c", "fix/typo");
            File.WriteAllText(Path.Combine(shop, "b.txt"), "b");
            Git(shop, "add", "b.txt");
            Git(shop, "commit", "-q", "-m", "typo");
            Git(shop, "switch", "-q", "main");
            Git(shop, "merge", "-q", "--ff-only", "fix/typo");
            Git(shop, "worktree", "add", "-q", Path.Combine(root, "shop-typo"), "fix/typo");
            // Just made: not merged, though it is where main is.
            Git(shop, "worktree", "add", "-q", "-b", "feat/login", Path.Combine(root, "shop-login"));
            File.WriteAllText(Path.Combine(root, "shop-login", "c.txt"), "c");
            File.WriteAllText(Path.Combine(root, "shop-login", "a.txt"), "changed");

            var common = Worktrees.CommonFolder(Path.Combine(root, "shop-login"));
            Assert.AreEqual(".git", Path.GetFileName(common));
            Assert.AreEqual("shop", Path.GetFileName(Path.GetDirectoryName(common)));
            Assert.AreEqual(common, Worktrees.CommonFolder(shop), true);
            Assert.IsNull(Worktrees.CommonFolder(root));
            var listed = Worktrees.Read(common!, false)!;
            Assert.IsTrue(listed.Worktrees.All(item => item.Changed is null && item.MergedInto is null), "closed, git only lists them");
            var repo = Worktrees.Read(common!, true)!;
            Assert.AreEqual("shop", repo.Name);
            Assert.IsTrue(repo.HasLinked);
            var (main, typo, login) = (repo.Worktrees[0], repo.Worktrees.Single(item => item.Branch == "fix/typo"), repo.Worktrees.Single(item => item.Branch == "feat/login"));
            Assert.IsTrue(main.IsMain);
            Assert.AreEqual(0, main.Changed);
            Assert.IsNull(main.MergedInto, "main is never merged into itself");
            Assert.AreEqual("main", typo.MergedInto);
            Assert.AreEqual(0, typo.Changed);
            Assert.IsNull(login.MergedInto, "just made: nothing of it is merged");
            Assert.AreEqual(2, login.Changed);
        }
        finally
        {
            // Git marks its objects read-only.
            foreach (var file in new DirectoryInfo(root).EnumerateFiles("*", SearchOption.AllDirectories)) file.Attributes = FileAttributes.Normal;
            Directory.Delete(root, true);
        }
    }
}

/// Coding agents found by their processes, and toasts.
[TestClass]
public class AgentAndToastTests
{
    [TestMethod]
    public void WhichProgramIsWhichAgent()
    {
        foreach (var (program, line, kind) in new (string, string?, AgentKind?)[]
        {
            ("claude.exe", @"""C:\Users\me\.local\bin\claude.exe""", AgentKind.ClaudeCode),
            ("claude", @"""C:\Users\me\AppData\Local\AnthropicClaude\app-1.0\claude.exe""", null),
            ("claude.exe", @"""C:\x\claude.exe"" --type=renderer --lang=en", null),
            ("node.exe", @"node C:\Users\me\AppData\Roaming\npm\node_modules\@anthropic-ai\claude-code\cli.js", AgentKind.ClaudeCode),
            ("node", "node C:/npm/node_modules/@openai/codex/bin/codex.js", AgentKind.Codex),
            ("codex.exe", null, AgentKind.Codex),
            ("node.exe", @"node C:\npm\node_modules\@google\gemini-cli\dist\index.js", AgentKind.Gemini),
            ("node.exe", "node server.js", null),
            ("python.exe", "python claude-code/cli.js", null),
            ("notepad.exe", null, null),
        })
            Assert.AreEqual(kind, Agents.Kind(program, line), $"{program} {line}");
    }

    [TestMethod]
    public void AnAgentStartedByAnotherOfItsKindCountsOnce()
    {
        var at = DateTime.UtcNow;
        var list = Agents.Distinct([(new AgentProcess(AgentKind.Codex, 10, null, at), 1), (new AgentProcess(AgentKind.Codex, 11, null, at), 10), (new AgentProcess(AgentKind.ClaudeCode, 12, null, at), 10)]);
        CollectionAssert.AreEqual((int[])[10, 12], list.Select(item => item.Pid).ToArray());
    }

    [TestMethod]
    public void TheFolderAProgramWorksIn()
    {
        var folder = Directory.CreateTempSubdirectory("lcc folder ").FullName;
        using var process = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "ping.exe"), "-n 30 127.0.0.1") { WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true })!;
        try
        {
            Thread.Sleep(500);
            Assert.AreEqual(folder.TrimEnd('\\'), Agents.Folder(process.Id), true);
            Assert.IsNull(Agents.Folder(4), "not ours to read");
        }
        finally { process.Kill(); process.WaitForExit(); Directory.Delete(folder, true); }
    }

    [TestMethod]
    public void WhichCommandsGetAToast()
    {
        var id = Guid.NewGuid();
        Assert.IsNull(Toasts.For(id, "npm test", RunState.Finished, 0, TimeSpan.FromSeconds(9)), "quick and fine");
        Assert.IsNull(Toasts.For(id, "npm test", RunState.Finished, 1, TimeSpan.FromSeconds(1)), "a quick failure is seen where it was typed");
        Assert.IsNull(Toasts.For(id, "npm run dev", RunState.Stopped, 1, TimeSpan.FromMinutes(5)), "stopped on purpose");
        Assert.IsNull(Toasts.For(id, "npm run dev", RunState.Running, 0, TimeSpan.FromMinutes(5)));
        var done = Toasts.For(id, "npm run build", RunState.Finished, 0, TimeSpan.FromSeconds(75))!;
        Assert.AreEqual(("npm is done", "in 1m 15s", false, 4.0), (done.Title, done.Detail, done.Failed, done.Duration.TotalSeconds));
        Assert.IsNull(done.Side);
        var failed = Toasts.For(id, @"& C:\tools\pytest.exe -q; echo x", RunState.Finished, 2, TimeSpan.FromSeconds(3))!;
        Assert.AreEqual(("pytest failed", "exit 2", "after 3s", 8.0), (failed.Title, failed.Side, failed.Detail, failed.Duration.TotalSeconds));
        Assert.AreEqual("Failed: pytest failed, exit 2. after 3s", failed.Spoken);
        Assert.AreEqual("Start-Sleep failed", Toasts.For(id, "Start-Sleep 4; exit 4", RunState.Finished, 4, TimeSpan.FromSeconds(4))!.Title);
        Assert.AreEqual("x failed", Toasts.For(id, "GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123 x", RunState.Finished, 1, TimeSpan.FromSeconds(3))!.Title, "a variable is not the program");
        Assert.AreEqual("A command failed", Toasts.For(id, "''", RunState.Finished, 1, TimeSpan.FromSeconds(3))!.Title);
    }

    [TestMethod]
    public void AToastIsWhereThePillIsAndOnTheScreen()
    {
        var area = new Box(0, 0, 1920, 1040);
        foreach (var edge in Enum.GetValues<Edge>())
            foreach (var along in (double[])[0, 0.5, 1])
            {
                var layout = new DockLayout(new Place(edge, along, "x"), area);
                foreach (var (width, height) in new[] { (220.0, 48.0), (352.0, 60.0), (500.0, 40.0) })
                {
                    var toast = layout.Toast(width, height);
                    var window = new Box(0, 0, DockLayout.WindowWidth, DockLayout.WindowHeight);
                    Assert.IsTrue(window.Contains(toast), $"{edge} {along}: {toast}");
                    Assert.IsTrue(area.Contains(toast with { X = toast.X + layout.Window.X, Y = toast.Y + layout.Window.Y }), $"{edge} {along}: off the screen");
                    Assert.AreEqual(layout.GrowsUp ? layout.Pill.Bottom : layout.Pill.Y, layout.GrowsUp ? toast.Bottom : toast.Y, 0.01, $"{edge}: from the pill's edge");
                }
            }
    }
}
