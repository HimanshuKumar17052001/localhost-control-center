using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO.Pipes;
using System.Text;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// The PowerShell hook: what it sends, how the app reads it, and the profile's line.
[TestClass]
public class ShellHookTests
{
    const string Line = """if (Test-Path -LiteralPath "$env:LOCALAPPDATA\LocalhostControlCenter\lcc.ps1") { . "$env:LOCALAPPDATA\LocalhostControlCenter\lcc.ps1" }""";

    [TestMethod]
    public void WhatTheHookSendsIsRead()
    {
        var command = (CommandEvent)CommandEventReader.Read("""{"type":"command_finished","command":"npm test","exit_code":1,"duration":12.5,"cwd":"C:\\code\\shop","term_program":"Windows Terminal","shell":"pwsh 7.5.0","shell_pid":4242,"finished_at":1733900000.5}""")!;
        Assert.AreEqual(("npm test", 1, 12.5, @"C:\code\shop", "Windows Terminal", "pwsh 7.5.0", 4242), (command.Command, command.ExitCode, command.Duration, command.Folder, command.Terminal, command.Shell, command.ShellPid));
        Assert.AreEqual(new DateTime(2024, 12, 11, 6, 53, 20, 500, DateTimeKind.Utc), command.FinishedAt);
        Assert.IsFalse(command.Quick);
        Assert.IsFalse(command.ChangesCluster);
        var env = (ShellEnvEvent)CommandEventReader.Read("""{"type":"shell_env","aws_profile":"dev","kubeconfig":"","shell_pid":7}""")!;
        Assert.AreEqual(new ShellEnvEvent("dev", null, 7), env);
        var quick = (CommandEvent)CommandEventReader.Read("""{"type":"command_finished","command":"k delete pod x","exit_code":0,"duration":0.4,"quick":true,"resolved":"kubectl delete pod x"}""")!;
        Assert.IsTrue(quick.Quick);
        Assert.IsTrue(quick.ChangesCluster, "behind an alias");
        Assert.IsFalse(((CommandEvent)CommandEventReader.Read("""{"type":"command_finished","command":"k get pods","exit_code":0,"duration":30,"resolved":"kubectl get pods"}""")!).ChangesCluster);
        Assert.IsTrue(((CommandEvent)CommandEventReader.Read("""{"type":"command_finished","command":"kubectl delete pod x","exit_code":0,"duration":30}""")!).ChangesCluster);
        var cut = (CommandEvent)CommandEventReader.Read($$"""{"type":"command_finished","command":"{{new string('a', 5000)}}","exit_code":0,"duration":30}""")!;
        Assert.AreEqual(CommandEventReader.MaxCommandLength, cut.Command.Length);
    }

    [TestMethod]
    public void AnythingElseIsDropped()
    {
        foreach (var line in (string[])[
            "", "not json", "[]", "{}", """{"type":"other","command":"x","exit_code":0,"duration":1}""",
            """{"type":"command_finished","exit_code":0,"duration":1}""", """{"type":"command_finished","command":"x","exit_code":"0","duration":1}""",
            """{"type":"command_finished","command":"x","exit_code":0,"duration":-1}""", """{"type":"command_finished","command":"x","exit_code":0}""",
            """{"type":"command_finished","command":"x","exit_code":0,"duration":1""",
            $$"""{"type":"command_finished","command":"{{new string('a', 70_000)}}","exit_code":0,"duration":1}""",
        ])
            Assert.IsNull(CommandEventReader.Read(line), line.Length > 80 ? line[..80] : line);
    }

    [TestMethod]
    public void TheToastsAreTheMacs()
    {
        CommandEvent Event(string command, int code, double seconds, bool quick = false) => new(command, code, seconds, @"C:\code\shop", DateTime.UtcNow) { Quick = quick };
        var done = CommandEventReader.Toast(Event("npm run build", 0, 75))!;
        Assert.AreEqual(("npm is done", null, "in 1m 15s in shop", ToastKind.Done, "Commands"), (done.Title, done.Side, done.Detail, done.Kind, done.Section));
        var failed = CommandEventReader.Toast(Event("pytest -q", 2, 3))!;
        Assert.AreEqual(("pytest failed", "exit 2", "after 3s in shop", ToastKind.Failed), (failed.Title, failed.Side, failed.Detail, failed.Kind));
        Assert.IsNull(CommandEventReader.Toast(Event("npm run dev", 130, 300)), "stopped with Ctrl-C");
        Assert.IsNull(CommandEventReader.Toast(Event("next dev", 1, 0.5, quick: true)), "sent only for its port");
    }

    [TestMethod]
    public void TheLineNamesTheScriptByItsVariable()
    {
        Assert.AreEqual(Line, ShellHook.ProfileLine(@"C:\Users\me\AppData\Local\LocalhostControlCenter", @"C:\Users\me\AppData\Local"));
        Assert.AreEqual("""if (Test-Path -LiteralPath 'D:\it''s\lcc.ps1') { . 'D:\it''s\lcc.ps1' }""", ShellHook.ProfileLine(@"D:\it's", @"C:\Users\me\AppData\Local"));
        Assert.IsTrue(Line.All(char.IsAscii), "the same in every encoding a profile has");
        var targets = ShellHook.Targets("docs", @"C:\pwsh\pwsh.exe", @"C:\ps\powershell.exe");
        CollectionAssert.AreEqual((string[])[Path.Combine("docs", "PowerShell", "Microsoft.PowerShell_profile.ps1"), Path.Combine("docs", "WindowsPowerShell", "Microsoft.PowerShell_profile.ps1")], targets.Select(item => item.Path).ToList());
        Assert.AreEqual("PowerShell 7", targets[0].Shell);
        Assert.IsNull(ShellHook.Blocks("pwsh", "RemoteSigned"));
        Assert.IsNotNull(ShellHook.Blocks("Windows PowerShell", "Restricted"));
        Assert.IsNotNull(ShellHook.Blocks("Windows PowerShell", "AllSigned"));
        var script = ShellHook.Script(@"C:\it's\events.pipe");
        StringAssert.Contains(script, @"file = 'C:\it''s\events.pipe'");
        Assert.IsFalse(script.Contains("<name file>"));
        Assert.IsTrue(CommandEventServer.IsName("LocalhostControlCenter-0123456789abcdef0123456789abcdef"));
        Assert.IsFalse(CommandEventServer.IsName(@"LocalhostControlCenter-0123456789abcdef0123456789abcde\"));
    }

    // The profile

    string folder = "";

    [TestInitialize]
    public void MakeFolder() => folder = Directory.CreateTempSubdirectory("lcc profile ").FullName;

    [TestCleanup]
    public void RemoveFolder() { try { Directory.Delete(folder, true); } catch { } }

    string Profile(byte[]? bytes = null)
    {
        var path = Path.Combine(folder, "PowerShell", "profile.ps1");
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        if (bytes is not null) File.WriteAllBytes(path, bytes);
        return path;
    }

    static readonly DateTime Now = new(2026, 12, 27, 15, 4, 5);

    [TestMethod]
    public void AMissingProfileIsMadeWithTheLineAndAMark()
    {
        var path = Path.Combine(folder, "WindowsPowerShell", "profile.ps1");
        Assert.AreEqual(ProfileStatus.Missing, ProfileEditor.State(path, Line).Status);
        Assert.IsNull(ProfileEditor.Add(path, Line, now: Now));
        CollectionAssert.AreEqual(new UTF8Encoding(true).GetPreamble().Concat(Encoding.UTF8.GetBytes(ProfileEditor.Marker + "\r\n" + Line + "\r\n")).ToArray(), File.ReadAllBytes(path));
        Assert.AreEqual(ProfileStatus.SetUp, ProfileEditor.State(path, Line).Status);
        Assert.ThrowsExactly<ProfileException>(() => ProfileEditor.Add(path, Line), "never twice");
    }

    [TestMethod]
    public void TheLineGoesAtTheEndAfterACopy()
    {
        var before = Encoding.UTF8.GetBytes("Import-Module posh-git\r\nSet-Alias k kubectl");
        var path = Profile(before);
        var copy = ProfileEditor.Add(path, Line, now: Now)!;
        Assert.AreEqual(path + ".lcc-backup-20261227-150405", copy);
        CollectionAssert.AreEqual(before, File.ReadAllBytes(copy));
        Assert.AreEqual("Import-Module posh-git\r\nSet-Alias k kubectl\r\n\r\n" + ProfileEditor.Marker + "\r\n" + Line + "\r\n", File.ReadAllText(path));
        Assert.AreEqual(path + ".lcc-backup-20261227-150405-2", ProfileEditor.Remove(path, Line, Now), "a second copy does not replace the first");
        Assert.AreEqual("Import-Module posh-git\r\nSet-Alias k kubectl\r\n", File.ReadAllText(path), "the comment and the blank line above it go too");
    }

    [TestMethod]
    public void TheFileKeepsItsEncoding()
    {
        // Windows PowerShell's `"..." > $PROFILE` writes UTF-16 with a mark.
        var utf16 = Profile([.. Encoding.Unicode.GetPreamble(), .. Encoding.Unicode.GetBytes("Write-Host 'hé'\r\n")]);
        ProfileEditor.Add(utf16, Line, now: Now);
        var bytes = File.ReadAllBytes(utf16);
        CollectionAssert.AreEqual(Encoding.Unicode.GetPreamble(), bytes[..2]);
        Assert.AreEqual("Write-Host 'hé'\r\n\r\n" + ProfileEditor.Marker + "\r\n" + Line + "\r\n", Encoding.Unicode.GetString(bytes[2..]));
        ProfileEditor.Remove(utf16, Line, Now);
        CollectionAssert.AreEqual((byte[])[.. Encoding.Unicode.GetPreamble(), .. Encoding.Unicode.GetBytes("Write-Host 'hé'\r\n")], File.ReadAllBytes(utf16));

        // ANSI, as Windows PowerShell 5.1 reads a file without a mark: every byte stays.
        File.Delete(utf16);
        byte[] ansi = [.. Encoding.ASCII.GetBytes("Write-Host 'h"), 0xE9, .. Encoding.ASCII.GetBytes("'\n")];
        var path = Profile(ansi);
        ProfileEditor.Add(path, Line, now: Now.AddSeconds(1));
        CollectionAssert.AreEqual(ansi.Concat(Encoding.ASCII.GetBytes("\n" + ProfileEditor.Marker + "\n" + Line + "\n")).ToArray(), File.ReadAllBytes(path), "and its line ends");
        ProfileEditor.Remove(path, Line, Now.AddSeconds(1));
        CollectionAssert.AreEqual(ansi, File.ReadAllBytes(path));
    }

    [TestMethod]
    public void ALineInAnotherFormIsOfferedForReplacement()
    {
        var curly = Line.Replace("\"$env", "\u201C$env").Replace("lcc.ps1\"", "lcc.ps1\u201D");
        var path = Profile(Encoding.UTF8.GetBytes($"Import-Module posh-git\r\n{curly}\r\n"));
        var state = ProfileEditor.State(path, Line);
        Assert.AreEqual(ProfileStatus.OtherLine, state.Status);
        CollectionAssert.AreEqual((int[])[2], state.Lines);
        Assert.ThrowsExactly<ProfileException>(() => ProfileEditor.Add(path, Line));
        ProfileEditor.Add(path, Line, replacingOtherLines: true, now: Now);
        Assert.AreEqual("Import-Module posh-git\r\n\r\n" + ProfileEditor.Marker + "\r\n" + Line + "\r\n", File.ReadAllText(path));
    }

    [TestMethod]
    public void AnIndentedLineStays()
    {
        var path = Profile(Encoding.UTF8.GetBytes($"if ($host.Name -eq 'ConsoleHost') {{\n    {Line}\n}}\n"));
        Assert.AreEqual(ProfileStatus.SetUp, ProfileEditor.State(path, Line).Status);
        var error = Assert.ThrowsExactly<ProfileException>(() => ProfileEditor.Remove(path, Line));
        StringAssert.Contains(error.Message, "indented, line 2");
        Assert.AreEqual(0, Directory.GetFiles(Path.GetDirectoryName(path)!, "*.lcc-backup-*").Length, "and nothing was copied");
    }

    [TestMethod]
    public void SomeFilesAreLeftAlone()
    {
        var path = Profile(Encoding.UTF8.GetBytes("Import-Module x\r\n'Set-Alias g git' >> $PROFILE\r\n"));
        var state = ProfileEditor.State(path, Line);
        Assert.AreEqual(ProfileStatus.Problem, state.Status);
        StringAssert.Contains(state.Problem ?? "", "line 2 adds text to a profile");
        Assert.ThrowsExactly<ProfileException>(() => ProfileEditor.Add(path, Line));
        Profile(new byte[ProfileEditor.SizeLimit + 1]);
        StringAssert.Contains(ProfileEditor.State(path, Line).Problem ?? "", "far larger than usual");
        Profile([0x41, 0x00, 0x42]);
        StringAssert.Contains(ProfileEditor.State(path, Line).Problem ?? "", "could not be read as text");
        File.Delete(path);
        Directory.CreateDirectory(path);
        Assert.AreEqual(ProfileStatus.Problem, ProfileEditor.State(path, Line).Status);
    }

    [TestMethod]
    public void AProfileThatIsALinkStaysOne()
    {
        var target = Path.Combine(folder, "dotfiles.ps1");
        File.WriteAllText(target, "Import-Module x\n");
        var path = Profile();
        try { File.CreateSymbolicLink(path, target); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Assert.Inconclusive($"no links here: {error.Message}"); }
        ProfileEditor.Add(path, Line, now: Now);
        Assert.IsNotNull(new FileInfo(path).LinkTarget);
        Assert.AreEqual("Import-Module x\n\n" + ProfileEditor.Marker + "\n" + Line + "\n", File.ReadAllText(target));
        ProfileEditor.Remove(path, Line, Now);
        Assert.IsNotNull(new FileInfo(path).LinkTarget);
        Assert.AreEqual("Import-Module x\n", File.ReadAllText(target));
    }

    // On Windows: the pipe, and real PowerShell

    static readonly string[] Shells = OperatingSystem.IsWindows() ? [Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"), CommandRun.FindShell()] : [];

    [TestMethod]
    public void OnlyWhatTheHookSendsIsTaken()
    {
        if (!OperatingSystem.IsWindows()) Assert.Inconclusive("needs Windows");
        var got = new BlockingCollection<object>();
        using (var server = new CommandEventServer(folder, got.Add))
        {
            Assert.IsNull(server.Start());
            var name = File.ReadAllText(CommandEventServer.NameFile(folder));
            Assert.IsTrue(CommandEventServer.IsName(name), name);
            foreach (var text in (string[])["garbage\n{\"type\":\"command_finished\",\"command\":\"npm test\",\"exit_code\":3,\"duration\":11}\n", "{\"type\":\"shell_env\",\"aws_profile\":\"dev\"}"])
            {
                using var pipe = new NamedPipeClientStream(".", name, PipeDirection.Out);
                pipe.Connect(2000);
                pipe.Write(Encoding.UTF8.GetBytes(text));
            }
            var items = new List<object>();
            while (items.Count < 2 && got.TryTake(out var item, 10_000)) items.Add(item);
            var command = items.OfType<CommandEvent>().Single();
            Assert.AreEqual(("npm test", 3), (command.Command, command.ExitCode));
            Assert.AreEqual("dev", items.OfType<ShellEnvEvent>().Single().AwsProfile);
            Assert.IsFalse(got.TryTake(out _, 300), "the garbage is dropped");
        }
        Assert.IsFalse(File.Exists(CommandEventServer.NameFile(folder)), "shells don't wait for an app that is gone");
    }

    /// The hook in a real shell. Without a console there's no history of typed commands, so
    /// the test adds the entries a console would, and calls the prompt as a console does.
    [TestMethod]
    public void ARealPowerShellReportsWhatTheMacWould()
    {
        if (!OperatingSystem.IsWindows()) Assert.Inconclusive("needs Windows");
        foreach (var shell in Shells.Distinct())
        {
            var data = Directory.CreateDirectory(Path.Combine(folder, Path.GetFileNameWithoutExtension(shell))).FullName;
            ShellHook.Install(data);
            var got = new BlockingCollection<object>();
            using var server = new CommandEventServer(data, got.Add);
            Assert.IsNull(server.Start());
            var script = $$"""
                function prompt { "ok=$($global:?) code=$global:LASTEXITCODE> " }
                . '{{Path.Combine(data, ShellHook.FileName).Replace("'", "''")}}'
                # Plain values: Windows PowerShell's Add-History takes no wrapped ones (Get-Date's).
                function Ran($line, $seconds, $status = 'Completed') { $now = [datetime]::Now; Add-History -InputObject ([pscustomobject]@{ CommandLine = [string]$line; ExecutionStatus = [Management.Automation.Runspaces.PipelineState]$status; StartExecutionTime = $now.AddSeconds(-$seconds); EndExecutionTime = $now }) }
                $first = prompt
                Ran 'npm test' 3; $null = prompt
                $global:LCC_MIN_SECONDS = 1
                Ran 'npm run build' 3; $null = prompt
                Ran ' a private one' 30; $null = prompt
                Ran 'vim notes.txt' 30; $null = prompt
                Ran 'npm run dev' 40 'Stopped'; $null = prompt
                Ran 'Start-Sleep 11; cmd /c exit 4' 11.5; cmd /c exit 4; $failed = prompt
                $after = $LASTEXITCODE
                Set-Alias k kubectl
                Ran 'k delete pod web-1' 30; $null = prompt
                Ran 'next dev --port 3000' 0.5; cmd /c exit 1; $null = prompt
                . '{{Path.Combine(data, ShellHook.FileName).Replace("'", "''")}}'
                $again = prompt
                # A prompt that a profile set after the hook's line, as starship does: wrapped
                # once the shell is idle (here at once).
                function global:prompt { 'starship> ' }
                & $global:__lcc.wrap
                $wrapped = prompt
                "[$first][$failed][$after][$again][$wrapped][$((Get-Item function:prompt).Definition -match 'lcc-prompt-wrapper')]"
                """;
            var start = new ProcessStartInfo(shell) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, WorkingDirectory = data };
            foreach (var argument in (string[])["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script]) start.ArgumentList.Add(argument);
            using var process = Process.Start(start)!;
            var output = process.StandardOutput.ReadToEndAsync();
            var errors = process.StandardError.ReadToEndAsync();
            Assert.IsTrue(process.WaitForExit(120_000), shell);
            Assert.AreEqual("", errors.Result.Trim(), $"{shell} printed nothing of its own");
            Assert.AreEqual("[ok=True code=> ][ok=False code=4> ][4][ok=True code=1> ][starship> ][True]", output.Result.Trim(), $"{shell}: the prompt it wraps, $? and $LASTEXITCODE are as they were, and sourcing it again changes nothing");

            var events = new List<object>();
            while (got.TryTake(out var item, events.Count < 6 ? 20_000 : 500)) events.Add(item);
            var env = events.OfType<ShellEnvEvent>().ToList();
            Assert.IsTrue(env.Count >= 1 && env[0].ShellPid == process.Id, $"{shell}: the first prompt says which AWS profile and kubeconfig it has");
            var commands = events.OfType<CommandEvent>().ToList();
            CollectionAssert.AreEqual((string[])["npm run build", "npm run dev", "Start-Sleep 11; cmd /c exit 4", "k delete pod web-1", "next dev --port 3000"], commands.Select(item => item.Command).ToList(), shell);
            CollectionAssert.AreEqual((int[])[0, 130, 4, 0, 1], commands.Select(item => item.ExitCode).ToList(), $"{shell}: Ctrl-C is 130, as on the Mac");
            Assert.AreEqual(11.5, commands[2].Duration, 0.5);
            Assert.AreEqual(data, commands[2].Folder, true);
            StringAssert.StartsWith(commands[2].Shell ?? "", Path.GetFileNameWithoutExtension(shell).ToLowerInvariant() == "pwsh" ? "pwsh " : "powershell ");
            Assert.IsTrue(commands[3].ChangesCluster, $"{shell}: its alias is resolved");
            Assert.IsTrue(commands[4].Quick, $"{shell}: a quick failure is sent for its port");
            Assert.IsFalse(commands[0].Quick);
        }
    }
}
