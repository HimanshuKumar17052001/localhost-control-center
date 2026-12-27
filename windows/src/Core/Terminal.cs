using System.Diagnostics;
using System.Text;

namespace Lcc;

/// A new terminal window, for what the run box can't do: a program that needs a real
/// terminal, or a command that must go on after the app quits. Windows Terminal when it is
/// there, else a PowerShell window of its own. The shell stays open after the command.
public static class Terminal
{
    /// The program and its arguments for a window in `folder`; with a command, it runs
    /// there first, checked as in the run box. Everything goes in encoded, so no quote in
    /// it can change what runs.
    public static (string Program, List<string> Arguments) For(string? command, string folder, string shell, bool windowsTerminal, string guardFolder, string? commandFile = null)
    {
        List<string> inShell = ["-NoLogo"];
        if (command is not null) inShell.AddRange(["-NoExit", "-EncodedCommand", Encode(Script(command, guardFolder, commandFile))]);
        // A window of its own (-w new), never a tab in one the user has open somewhere.
        // Windows Terminal reads a ; as the start of another tab.
        return windowsTerminal ? ("wt.exe", ["-w", "new", "-d", folder.Replace(";", "\\;"), shell, .. inShell]) : (shell, inShell);
    }

    /// The command in a PowerShell window, after the user's profile: read with its aliases
    /// as the run box reads it, and not run when it may change a cluster or could not be
    /// checked. Then it runs with the stand-ins in the way of kubectl and the like, one line
    /// after the other, and stops at the first that fails: what follows `cd build` must not
    /// run elsewhere. Afterwards the shell is as it was, the user's own.
    /// A long command comes in a file (`commandFile`), which the script reads and deletes: a
    /// command line holds only 32,767 characters.
    public static string Script(string command, string guardFolder, string? commandFile = null) => $$"""
        $lcc = @{ command = {{(commandFile is null ? $"[Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('{Encode(command)}'))" : $"[IO.File]::ReadAllText({PowerShellText.Quote(commandFile)}, [Text.Encoding]::UTF8)")}}; guard = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('{{Encode(guardFolder)}}')); tools = '{{string.Join(' ', ClusterRule.Tools)}}' -split ' ' }
        {{(commandFile is null ? "" : $"Remove-Item -LiteralPath {PowerShellText.Quote(commandFile)} -ErrorAction Ignore")}}
        try {
        {{RunScript.Check}}
            if ($lcc.verdict -eq 'cluster') { Write-Host "PS> $($lcc.command)" -ForegroundColor DarkGray; Write-Host 'Not run: this may change a cluster. Check the context here, then run it yourself.' -ForegroundColor Yellow }
            elseif ($lcc.verdict) { Write-Host "PS> $($lcc.command)" -ForegroundColor DarkGray; Write-Host 'Not run: it could not be checked whether this changes a cluster. Run it yourself here.' -ForegroundColor Yellow }
            elseif ($lcc.errors.Count) { Write-Host "PS> $($lcc.command)" -ForegroundColor DarkGray; $lcc.errors | ForEach-Object { Write-Host "Line $($_.Extent.StartLineNumber): $($_.Message)" -ForegroundColor Red } }
            else {
                $lcc.lookup = $ExecutionContext.InvokeCommand.PostCommandLookupAction
                try {
        {{RunScript.Guard}}
        {{RunScript.Parts}}
                    for ($lcc.at = 0; $lcc.at -lt $lcc.parts.Count; $lcc.at++) {
                        $lcc.text = $lcc.command.Substring($lcc.parts[$lcc.at][0], $lcc.parts[$lcc.at][1] - $lcc.parts[$lcc.at][0])
                        Write-Host "PS> $($lcc.text)" -ForegroundColor DarkGray
                        & $lcc.front
                        $global:LASTEXITCODE = 0
                        $lcc.ok = $false
                        try { . ([scriptblock]::Create($lcc.text + "`n`$lcc.ok = `$?")) } catch { Write-Host $_ -ForegroundColor Red }
                        if ($LASTEXITCODE -ne 0 -or -not $lcc.ok) { if ($lcc.at -lt $lcc.parts.Count - 1) { Write-Host 'Stopped: that line failed, so the next ones did not run.' -ForegroundColor Yellow }; break }
                    }
                }
                # The stand-ins go; what the command did to the PATH (an activated .venv) stays.
                finally { $env:PATH = @($env:PATH -split ';' | Where-Object { $_ -and -not $_.StartsWith($lcc.guard, 'OrdinalIgnoreCase') }) -join ';'; $ExecutionContext.InvokeCommand.PostCommandLookupAction = $lcc.lookup; Remove-Item Env:LCC_GUARD_REAL -ErrorAction Ignore }
            }
        }
        finally { Remove-Variable lcc -Scope Global -ErrorAction Ignore }
        """;

    public static string Encode(string script) => Convert.ToBase64String(Encoding.Unicode.GetBytes(script));

    /// Opens it. Returns what went wrong. A command that may change a cluster is never run
    /// this way: it is for copying only, as everywhere in the app. `prepare` puts the
    /// stand-ins in place.
    public static string? Open(string? command, string folder, string guardFolder, Action? prepare = null, string? shell = null)
    {
        if (command is not null && ClusterRule.TextChanges(command)) return "This may change a cluster. Copy it and check the context in your terminal first.";
        if (!Folders.Exists(folder)) return $"The folder {Folders.Short(folder)} is gone or can't be opened.";
        if (command is not null)
            try { prepare?.Invoke(); }
            catch (Exception error) { return $"Not run: the check for cluster changes could not be put in place ({error.Message})."; }
        shell ??= CommandRun.FindShell();
        string? file = null;
        if (command is not null && command.Length > LongCommand)
            try { file = WriteCommand(command, Path.Combine(Path.GetDirectoryName(guardFolder.TrimEnd('\\', '/'))!, "run")); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return $"Could not open a terminal: {error.Message}"; }
        foreach (bool windowsTerminal in (bool[])[true, false])
        {
            var (program, arguments) = For(command, folder, shell, windowsTerminal, guardFolder, file);
            var start = new ProcessStartInfo(program) { UseShellExecute = true, WorkingDirectory = folder };
            foreach (var argument in arguments) start.ArgumentList.Add(argument);
            try { Process.Start(start)?.Dispose(); return null; }
            catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
            {
                if (windowsTerminal) continue;
                if (file is not null) File.Delete(file);
                return $"Could not open a terminal: {error.Message}";
            }
        }
        return null;
    }

    /// Longer than this, a command goes in a file: encoded twice it takes seven times its
    /// length on the command line.
    public const int LongCommand = 1500;

    /// The command in a file of its own, in the app's folder, which only the user can read.
    /// Files a window never took are cleared after an hour.
    public static string WriteCommand(string command, string folder)
    {
        Directory.CreateDirectory(folder);
        foreach (var old in Directory.EnumerateFiles(folder, "command-*.txt"))
            try { if (DateTime.UtcNow - File.GetLastWriteTimeUtc(old) > TimeSpan.FromHours(1)) File.Delete(old); } catch (IOException) { }
        var path = Path.Combine(folder, $"command-{Guid.NewGuid():N}.txt");
        File.WriteAllText(path, command, new UTF8Encoding(false));
        return path;
    }
}
