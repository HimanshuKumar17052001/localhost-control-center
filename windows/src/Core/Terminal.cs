using System.Diagnostics;
using System.Text;

namespace Lcc;

/// A new terminal window, for what the run box can't do: a program that needs a real
/// terminal, or a command that must go on after the app quits. Windows Terminal when it is
/// there, else a PowerShell window of its own. The shell stays open after the command.
public static class Terminal
{
    /// The program and its arguments for a window in `folder`; with a command, it runs
    /// there first. The command goes in encoded, so no quote in it can change what runs.
    public static (string Program, List<string> Arguments) For(string? command, string folder, string shell, bool windowsTerminal)
    {
        List<string> inShell = ["-NoLogo"];
        if (command is not null) inShell.AddRange(["-NoExit", "-EncodedCommand", Encode(Script(command))]);
        // A window of its own (-w new), never a tab in one the user has open somewhere.
        return windowsTerminal ? ("wt.exe", ["-w", "new", "-d", folder, shell, .. inShell]) : (shell, inShell);
    }

    /// Shows the command, as a prompt would, then runs it.
    public static string Script(string command) => $"Write-Host ('PS> ' + '{command.Replace("'", "''")}') -ForegroundColor DarkGray\n{command}";

    public static string Encode(string script) => Convert.ToBase64String(Encoding.Unicode.GetBytes(script));

    /// Opens it. Returns what went wrong. A command that may change a cluster is never run
    /// this way: it is for copying only, as everywhere in the app.
    public static string? Open(string? command, string folder, string? shell = null)
    {
        if (command is not null && ClusterRule.TextChanges(command)) return "This may change a cluster. Copy it and check the context in your terminal first.";
        if (!Folders.Exists(folder)) return $"The folder {Folders.Short(folder)} is gone or can't be opened.";
        shell ??= CommandRun.FindShell();
        foreach (bool windowsTerminal in (bool[])[true, false])
        {
            var (program, arguments) = For(command, folder, shell, windowsTerminal);
            var start = new ProcessStartInfo(program) { UseShellExecute = true, WorkingDirectory = folder };
            foreach (var argument in arguments) start.ArgumentList.Add(argument);
            try { Process.Start(start)?.Dispose(); return null; }
            catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException) { if (!windowsTerminal) return $"Could not open a terminal: {error.Message}"; }
        }
        return null;
    }
}
