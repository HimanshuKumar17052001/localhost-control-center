using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// Real commands in a real PowerShell, in both the one that comes with Windows and version
/// 7. The guard program is the one in LCC_GUARD_EXE (see windows.yml).
[TestClass]
public class RunTests
{
    static string root = "", guard = "", bin = "", calls = "";
    static readonly string[] Shells = [Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"), CommandRun.FindShell()];
    readonly BlockingCollection<Action> work = [];

    [ClassInitialize]
    public static void Prepare(TestContext _)
    {
        root = Directory.CreateTempSubdirectory("lcc run ").FullName;
        (guard, bin, calls) = (Path.Combine(root, "guard"), Path.Combine(root, "bin"), Path.Combine(root, "calls.txt"));
        var program = Environment.GetEnvironmentVariable("LCC_GUARD_EXE") ?? throw new InvalidOperationException("LCC_GUARD_EXE is not set");
        GuardInstaller.Install(() => File.OpenRead(program), guard);
        // Stand-ins for the real tools: they write down how they were called.
        Directory.CreateDirectory(bin);
        foreach (var tool in (string[])["kubectl", "helm", "tsh"]) File.WriteAllText(Path.Combine(bin, tool + ".cmd"), $"@echo {tool} %*>>\"{calls}\"\r\n@echo {tool} ran: %*\r\n@if \"%1\"==\"diff\" findstr \"^\"\r\n");
        Environment.SetEnvironmentVariable("PATH", bin + ";" + Environment.GetEnvironmentVariable("PATH"));
        File.WriteAllText(Path.Combine(root, "deploy.cmd"), "@kubectl delete pod x\r\n");
        Directory.CreateDirectory(Path.Combine(root, "api", "src"));
    }

    [ClassCleanup]
    public static void CleanUp() { try { Directory.Delete(root, true); } catch { } }

    RunBox Box(string shell, string? folder = null) => new(work.Add, guard, shell) { Folder = folder ?? root };

    void Until(Func<bool> done, int seconds = 120)
    {
        var limit = Stopwatch.StartNew();
        while (!done())
        {
            Assert.IsTrue(limit.Elapsed.TotalSeconds < seconds, "took too long");
            if (work.TryTake(out var action, 100)) action();
        }
    }

    Run Result(RunBox box, string command)
    {
        Assert.IsTrue(box.Start(command), $"{command}: {box.Refused}");
        var run = box.Runs[0];
        Until(() => run.State != RunState.Running);
        return run;
    }

    [TestMethod]
    public void SeveralLinesRunInOrderAndStopAtTheFirstFailure()
    {
        foreach (var shell in Shells)
        {
            var box = Box(shell);
            var run = Result(box, "Write-Output one; 'two'");
            Assert.AreEqual((0, "one\ntwo"), (run.Code, run.Output.Text.TrimEnd()), shell);
            run = Result(box, "$name = 'x'\nWrite-Output \"hi $name\"");
            Assert.AreEqual("> $name = 'x'\n> Write-Output \"hi $name\"\nhi x", run.Output.Text.TrimEnd(), "one shell runs them all");
            run = Result(box, "cmd /c exit 3\nSet-Content ran.txt x");
            Assert.AreEqual(3, run.Code);
            run = Result(box, "Set-Location nowhere\nSet-Content ran.txt x");
            Assert.AreNotEqual(0, run.Code);
            Assert.IsFalse(File.Exists(Path.Combine(root, "ran.txt")), "what follows a failed cd does not run");
            run = Result(box, "foreach ($i in 1..2) {\n  \"n$i\"\n}\nfunction f {\n  'in f'\n}\nf # it's fine");
            StringAssert.EndsWith(run.Output.Text.TrimEnd(), "in f");
            Assert.AreEqual(0, run.Code, run.Output.Text);
            run = Result(box, "Write-Output \"open");
            Assert.AreEqual(1, run.Code, "a syntax error is said, and nothing runs");
            run = Result(box, "[Console]::Error.WriteLine('warn'); 'é–✓'");
            StringAssert.Contains(run.Output.Text, "é–✓");
            StringAssert.Contains(run.Output.Text, "warn");
            Assert.AreEqual(0, run.Code);
        }
    }

    [TestMethod]
    public void TheFolderFollowsCd()
    {
        var box = Box(Shells[1]);
        Assert.IsTrue(box.Start("cd api"));
        Assert.AreEqual(Path.Combine(root, "api"), box.Folder);
        Assert.AreEqual(0, box.Runs.Count, "no shell is needed for it");
        Assert.IsFalse(box.Start("cd nowhere"));
        Result(box, "cd src; 'x'");
        Assert.AreEqual(Path.Combine(root, "api", "src"), box.Folder);
    }

    [TestMethod]
    public void SeveralRunAtOnceAndStopEndsAllOfOne()
    {
        var box = Box(Shells[1]);
        Assert.IsTrue(box.Start("ping -n 60 127.0.0.1 | Out-Null"));
        Assert.IsTrue(box.Start("cmd /c \"ping -n 61 127.0.0.1\""));
        var run = Result(box, "'quick'");
        Assert.AreEqual(2, box.Running);
        Assert.AreEqual("quick", run.Output.Text.Trim());
        Until(() => Process.GetProcessesByName("PING").Length >= 2);
        box.StopAll();
        Until(() => box.Running == 0, 10);
        Assert.IsTrue(box.Runs.Where(item => item != run).All(item => item.State == RunState.Stopped));
        Until(() => Process.GetProcessesByName("PING").Length == 0, 5);
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll")] static extern bool FreeConsole();

    /// Ctrl-C first, so a program can close its files; a second Stop does not wait for it.
    [TestMethod]
    public void StopPressesCtrlC()
    {
        // The app has no console of its own either.
        FreeConsole();
        File.WriteAllText(Path.Combine(root, "serve.py"), "import sys, time\nprint('up', flush=True)\ntry:\n    time.sleep(60)\nexcept KeyboardInterrupt:\n    open(sys.argv[1], 'w').write('closed')\n    time.sleep(float(sys.argv[2]))\n");
        foreach (var shell in Shells)
        {
            var box = Box(shell);
            foreach (var (name, lingers, again) in new[] { ("quick.txt", 0, false), ("slow.txt", 4, false), ("stuck.txt", 50, true) })
            {
                var file = Path.Combine(root, name);
                Assert.IsTrue(box.Start($"python serve.py '{file}' {lingers}"));
                var run = box.Runs[0];
                Until(() => run.Output.Text.Contains("up"));
                var clock = Stopwatch.StartNew();
                box.Stop(run);
                Until(() => File.Exists(file), 5);
                Assert.IsTrue(run.State == RunState.Stopped || run.IsStopping);
                if (again) box.Stop(run);
                Until(() => run.State != RunState.Running, again ? 3 : lingers + 5);
                Assert.AreEqual(RunState.Stopped, run.State);
                if (!again) Assert.IsTrue(clock.Elapsed.TotalSeconds >= lingers, "it was left the time it needed");
                File.Delete(file);
            }
            Assert.AreEqual("x", Result(box, "'x'").Output.Text.Trim(), "what starts next is not stopped");
        }
    }

    /// Every way to hide a change, against a stand-in kubectl: it must never be called
    /// with one.
    [TestMethod]
    public void NoChangeReachesTheClusterHoweverItIsWritten()
    {
        foreach (var shell in Shells)
        {
            var box = Box(shell);
            foreach (var command in (string[])["kubectl delete pod x", "# it's once\nkubectl delete pod x", "Set-Alias k kubectl\nk delete pod x", "$k = 'kubectl'\n& $k delete pod x", "function f { kubectl delete pod x }\nf",
                "& (Get-Command kubectl) delete pod x", "cmd /c deploy.cmd", ".\\deploy.cmd", "iex ('kube' + 'ctl delete pod x')", "$v = 'delete'\nkubectl $v pod x", "Start-Process -Wait -NoNewWindow kubectl 'delete pod x'",
                "kubectl get pods | ForEach-Object { $t = 'kubectl'; & $t delete pod $_ }", "helm upgrade api .", "$h = 'helm'\n& $h upgrade api .", "$t = 'tsh'\n& $t kubectl delete pod x",
                // The PATH changed on the way, as by a script that reads it again or by mise.
                $"$env:PATH = '{bin};' + $env:PATH\n.\\deploy.cmd", $"$env:PATH = '{bin};' + $env:PATH; $k = 'kubectl'\n& $k delete pod x",
                // The tool by its full path, where no PATH is asked.
                $"$k = '{bin}\\kubectl.cmd'\n& $k delete pod x", $"function d {{ & '{bin}\\kubectl.cmd' @args }}\nd delete pod x",
                $"Set-Alias k '{bin}\\kubectl.cmd'\nk delete pod x", $"Set-Alias k '{bin}\\kubectl.cmd'; Set-Alias kk k; kk delete pod x", $"$k = '{bin}\\kubectl'\n& $k delete pod x",
                $"$k = '{bin}\\kubectl.cmd'\nStart-Process -Wait -NoNewWindow $k 'delete pod x'", $"$c = Get-Command '{bin}\\kubectl.cmd'\n& $c delete pod x",
                // Changed and used on one line.
                $"$env:PATH = '{bin};' + $env:PATH; .\\deploy.cmd", $"$env:PATH = '{bin};' + $env:PATH; cmd /c deploy.cmd"])
            {
                Run? run = null;
                if (box.Start(command)) { run = box.Runs[0]; Until(() => !box.Runs.Contains(run) || run.State != RunState.Running); }
                // Refused before it ran, or by the stand-in: not failed for another reason.
                Assert.IsTrue(box.Refused is not null || run!.Output.Text.Contains("may change a cluster"), $"{shell}\n{command}\n{run?.Output.Text}");
                var made = File.Exists(calls) ? File.ReadAllText(calls) : "";
                Assert.IsFalse(made.Contains("delete") || made.Contains("upgrade"), $"{shell}\n{command}\n{made}");
                File.Delete(calls);
            }
            var read = Result(box, "kubectl get pods -n \"a b\"");
            StringAssert.Contains(read.Output.Text, "kubectl ran: get pods -n");
            Assert.AreEqual(0, read.Code);
            StringAssert.Contains(Result(box, $"$k = '{bin}\\kubectl.cmd'\n& $k get nodes").Output.Text, "kubectl ran: get nodes", "reading by the full path works");
            // By its full path it gets its arguments and what is piped in as they are, and
            // another tool after it is still that other tool.
            string full = $"$k = '{bin}\\kubectl.cmd'\n";
            StringAssert.Contains(Result(box, full + "& $k get pods,svc -l \"a=b c\"").Output.Text, "kubectl ran: get pods,svc -l");
            StringAssert.Contains(Result(box, full + "'kind: Pod' | & $k diff -f -").Output.Text, "kind: Pod");
            StringAssert.Contains(Result(box, $"Set-Alias k '{bin}\\kubectl'\nk get nodes").Output.Text, "kubectl ran: get nodes");
            StringAssert.Contains(Result(box, full + "& $k get pods | ForEach-Object { helm list }").Output.Text, "helm ran: list");
            StringAssert.Contains(Result(box, "if (Get-Command microk8s -ErrorAction Ignore) { 'there' } else { 'none' }").Output.Text, "none");
        }
    }

    /// Run on a bookmark: here, in its folder, once at a time, until it is stopped. The run
    /// box stays in its own folder.
    [TestMethod]
    public void ABookmarkRunsHereOnceAndGoesOnUntilStopped()
    {
        var box = Box(Shells[1]);
        var api = Path.Combine(root, "api");
        var bookmark = new Bookmark("ping -n 60 127.0.0.1 | Out-Null", api);
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(bookmark, box).Way);
        var run = box.RunHere(bookmark.Command, bookmark.Folder)!;
        Assert.AreEqual((api, root), (run.Folder, box.Folder));
        Assert.AreSame(run, box.RunHere(bookmark.Command, bookmark.Folder), "not a second copy");
        Assert.AreEqual(1, box.Running);
        var offer = BookmarkRuns.Offer(bookmark, box);
        Assert.AreEqual((BookmarkWay.Running, run), (offer.Way, offer.Run));
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(bookmark with { Folder = root }, box).Way, "the same command in another folder is another bookmark");
        box.Stop(run);
        Until(() => run.State != RunState.Running, 20);
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(bookmark, box).Way);
        var again = box.RunHere(bookmark.Command, bookmark.Folder)!;
        Assert.AreNotSame(run, again);
        box.StopAll();
        Until(() => box.Running == 0, 10);
    }

    /// Found only by the shell, as behind an alias of the profile or a program in a
    /// variable: the bookmark is for copying from then on.
    [TestMethod]
    public void ABookmarkThatTheShellFindsChangingAClusterIsCopyOnlyFromThenOn()
    {
        var box = Box(Shells[1]);
        string? found = null;
        box.ClusterRefused += (command, _) => found = command;
        var bookmark = new Bookmark("$k = 'kubectl'\nStart-Process -Wait -NoNewWindow $k 'delete pod x'", root);
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(bookmark, box).Way, "nothing in the text says so");
        var run = box.RunHere(bookmark.Command, bookmark.Folder);
        Until(() => found is not null || run is null || run.State != RunState.Running);
        Assert.AreEqual(bookmark.Command, found);
        var marked = BookmarkRuns.MarkCopyOnly([bookmark, new Bookmark("dir", root)], found!, root)!;
        Assert.AreEqual(BookmarkWay.CopyOnly, BookmarkRuns.Offer(marked[0], box).Way);
        Assert.AreEqual(BookmarkWay.Here, BookmarkRuns.Offer(marked[1], box).Way);
    }

    /// What a terminal window the app opens runs: the same checks as the run box, lines that
    /// stop at the first failure, and the shell as it was afterwards.
    [TestMethod]
    public void ATerminalWindowChecksAsTheRunBoxDoes()
    {
        foreach (var shell in Shells)
        {
            string Ran(string command, string? file = null)
            {
                // As the window runs it, then one more line, as the user would type next.
                // PowerShell 7 puts its own folder first on the PATH: the stand-ins are counted.
                var script = Terminal.Script(command, guard, file) + $"\n'after: ' + @($env:PATH -split ';' | Where-Object {{ $_ -like {PowerShellText.Quote(guard + "*")} }}).Count + ' ' + ($env:PATH -split ';' -contains 'C:\\venv') + ' ' + [bool](Get-Variable lcc -ErrorAction Ignore) + ' ' + [bool]$ExecutionContext.InvokeCommand.PostCommandLookupAction";
                var start = new ProcessStartInfo(shell) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, WorkingDirectory = root };
                foreach (var argument in (string[])["-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand", Terminal.Encode(script)]) start.ArgumentList.Add(argument);
                using var process = Process.Start(start)!;
                var output = process.StandardOutput.ReadToEndAsync();
                var errors = process.StandardError.ReadToEndAsync();
                Assert.IsTrue(process.WaitForExit(60_000), shell);
                return output.Result + errors.Result;
            }
            File.Delete(calls);
            var read = Ran("kubectl get pods");
            StringAssert.Contains(read, "kubectl ran: get pods", $"{shell}: a read runs");
            StringAssert.Contains(read, "after: 0 False False False", $"{shell}: the PATH and the lookup are the user's again, and nothing is left behind");
            foreach (var command in (string[])["kubectl delete pod x", "$k = 'kubectl'\nStart-Process -Wait -NoNewWindow $k 'delete pod x'", "function f { kubectl delete pod x }\nf", "cmd /c deploy.cmd", $"$k = '{bin}\\kubectl.cmd'\n& $k delete pod x"])
            {
                var said = Ran(command);
                var made = File.Exists(calls) ? File.ReadAllText(calls) : "";
                Assert.IsFalse(made.Contains("delete"), $"{shell}\n{command}\n{said}");
                Assert.IsTrue(said.Contains("may change a cluster"), $"{shell}\n{command}: says why\n{said}");
                File.Delete(calls);
            }
            var stopped = Ran("Set-Location nowhere\nSet-Content ran3.txt x");
            Assert.IsFalse(File.Exists(Path.Combine(root, "ran3.txt")), $"{shell}: what follows a failed line does not run\n{stopped}");
            StringAssert.Contains(stopped, "Stopped: that line failed");
            StringAssert.Contains(Ran("echo ‘curly’"), "curly", $"{shell}: curly quotes are the command's own");
            // A long one comes in a file, which is gone once it was read.
            var longOne = $"'long: ' + '{new string('x', 3000)}'.Length";
            var file = Terminal.WriteCommand(longOne, Path.Combine(root, "run"));
            StringAssert.Contains(Ran(longOne, file), "long: 3000", shell);
            Assert.IsFalse(File.Exists(file), $"{shell}: the file is gone");
            StringAssert.Contains(Ran("$env:PATH = 'C:\\venv;' + $env:PATH; 'x'"), "after: 0 True False False", $"{shell}: what the command did to the PATH stays");
        }
    }

    [TestMethod]
    public void WithoutItsCheckNothingRuns()
    {
        var box = new RunBox(work.Add, Path.Combine(root, "nowhere"), Shells[1]) { Folder = root };
        Assert.IsTrue(box.Start("Set-Content ran2.txt x"));
        Until(() => box.Running == 0);
        Assert.IsFalse(box.Refused!.InTerminal);
        Assert.IsFalse(File.Exists(Path.Combine(root, "ran2.txt")));
    }

    [TestMethod]
    public void PortsAreListedAndOnlyMineStop()
    {
        var mine = new TcpListener(IPAddress.Loopback, 0);
        mine.Start();
        int port = ((IPEndPoint)mine.LocalEndpoint).Port;
        var listed = PortTable.Scan();
        var own = listed.Single(item => item.Port == port);
        Assert.AreEqual((Environment.ProcessId, Owner.Mine, false), (own.Pid, own.Owner, own.OnNetwork));
        Assert.IsNotNull(own.CommandLine);
        mine.Stop();
        Assert.IsNotNull(PortTable.Stop(own), "it no longer listens, so nothing is ended");
        var system = listed.First(item => item.Owner == Owner.System);
        Assert.IsNotNull(PortTable.Stop(system));

        // A server of ours in another process.
        using var server = Process.Start(new ProcessStartInfo("python", ["-m", "http.server", "0", "--bind", "127.0.0.1"]) { CreateNoWindow = true })!;
        Listener? found = null;
        Until(() => (found = PortTable.Scan().FirstOrDefault(item => item.Pid == server.Id)) is not null);
        StringAssert.Contains(found!.Arguments, "http.server");
        Assert.IsNotNull(PortTable.Stop(found with { Started = found.Started!.Value.AddSeconds(-5) }), "another process with the same number");
        Assert.IsFalse(server.HasExited);
        Assert.IsNull(PortTable.Stop(found));
        Assert.IsTrue(server.WaitForExit(3000));
    }
}
