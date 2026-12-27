using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace Lcc;

public enum EndKind { Exited, Cluster, Unchecked, NotRun }

/// How a command ended, and the folder the shell was in then.
public sealed record RunEnd(EndKind Kind, int Code, string? Folder, string? Message = null);

/// One command in a PowerShell of its own, with its output as it comes. It has no input,
/// so a command that asks something fails instead of waiting unseen. A job object holds it
/// and everything it starts, so `Stop` reaches all of it.
public sealed partial class CommandRun
{
    readonly Process process = new();
    readonly nint job;
    readonly string key = Guid.NewGuid().ToString("N");
    readonly object gate = new();
    readonly Action<string> onText;
    string head = "", held = "", mark = "", folder = "";
    int? code;
    int pid;
    bool stopped, ended;

    public bool WasStopped => stopped;

    /// `onText` and `onEnd` come on a background thread, the text first and all of it.
    public CommandRun(string command, string folder, string guard, string shell, Action<string> onText, Action<RunEnd> onEnd)
    {
        this.onText = onText;
        var start = process.StartInfo = new ProcessStartInfo(shell)
        {
            WorkingDirectory = Folders.Exists(folder) ? folder : Folders.Home, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
        };
        foreach (var argument in (string[])["-NoLogo", "-NonInteractive", "-Command", RunScript.Text]) start.ArgumentList.Add(argument);
        foreach (var (name, value) in new Dictionary<string, string>
        {
            ["LCC_RUN_COMMAND"] = command, ["LCC_RUN_FOLDER"] = folder, ["LCC_RUN_GUARD"] = guard, ["LCC_RUN_KEY"] = key, ["LCC_RUN_TOOLS"] = string.Join(' ', ClusterRule.Tools),
            // Plain output, and no program that waits for a key.
            ["NO_COLOR"] = "1", ["TERM"] = "dumb", ["PAGER"] = "", ["GIT_PAGER"] = "cat", ["GIT_TERMINAL_PROMPT"] = "0",
        }) start.Environment[name] = value;

        job = CreateJobObjectW(0, 0);
        EndWithApp(true);
        lock (Consoles) process.Start();
        pid = process.Id;
        if (!AssignProcessToJobObject(job, process.Handle))
        {
            var error = new Win32Exception();
            process.Kill(true);
            throw error;
        }
        process.StandardInput.Close();
        Task.Run(async () =>
        {
            var readers = Task.WhenAll(Read(process.StandardOutput, true), Read(process.StandardError, false));
            await process.WaitForExitAsync();
            // Something it started may keep the pipes open for as long as it lives.
            await Task.WhenAny(readers, Task.Delay(500));
            lock (gate)
            {
                if (held.Length > 0) onText(held);
                held = "";
            }
            onEnd(Result(process.ExitCode));
            // A program it opened (an editor, a browser) goes on.
            lock (gate)
            {
                if (!stopped) EndWithApp(false);
                ended = true;
                CloseHandle(job);
            }
            process.Dispose();
        });
    }

    RunEnd Result(int exit) => mark switch
    {
        "cluster" => new(EndKind.Cluster, exit, null),
        "unchecked" => new(EndKind.Unchecked, exit, null),
        "folder" => new(EndKind.NotRun, exit, null, "The folder is gone or can't be opened."),
        "start" => new(EndKind.Exited, code ?? exit, folder.Length == 0 ? null : folder),
        _ when stopped => new(EndKind.Exited, exit, null),
        _ => new(EndKind.NotRun, exit, null, $"PowerShell ended before it got to the command (exit {exit})."),
    };

    async Task Read(StreamReader reader, bool isOutput)
    {
        var buffer = new char[8192];
        try
        {
            for (int count; (count = await reader.ReadAsync(buffer)) > 0;)
                lock (gate) if (isOutput) Take(new string(buffer, 0, count)); else if (mark == "start") onText(new string(buffer, 0, count));
        }
        catch (Exception error) when (error is IOException or ObjectDisposedException or InvalidOperationException) { }
    }

    /// Drops what the profile prints, keeps what the command does, and takes out the marks.
    void Take(string text)
    {
        string lead = $"{RunScript.Mark}lcc:{key}:", close = $"{RunScript.Mark}\n";
        if (mark.Length == 0)
        {
            head += text;
            int at = head.IndexOf(lead, StringComparison.Ordinal), end = at < 0 ? -1 : head.IndexOf(close, at + lead.Length, StringComparison.Ordinal);
            if (end < 0) return;
            mark = head[(at + lead.Length)..end];
            text = head[(end + close.Length)..];
            head = "";
        }
        text = held + text;
        held = "";
        int last = text.IndexOf(lead, StringComparison.Ordinal);
        if (last >= 0)
        {
            int end = text.IndexOf(close, last + lead.Length, StringComparison.Ordinal);
            if (end < 0) { held = text[last..]; text = text[..last]; }
            else
            {
                // end:<code>:<folder>
                var parts = text[(last + lead.Length)..end].Split(':', 3);
                if (parts is ["end", var number, var path] && int.TryParse(number, out int value)) (code, folder) = (value, path);
                text = text[..last] + text[(end + close.Length)..];
            }
        }
        else if (text.LastIndexOf(RunScript.Mark) is >= 0 and var start && lead.StartsWith(text[start..], StringComparison.Ordinal))
        {
            // It may be the first part of the last mark.
            held = text[start..];
            text = text[..start];
        }
        if (text.Length > 0) onText(text);
    }

    /// Ctrl-C, so that `docker compose up` takes its containers down and a server closes its
    /// files. Docker gives a container ten seconds; what still runs after twelve is ended,
    /// with everything it started. So it is at once when asked a second time.
    public void Stop()
    {
        lock (gate)
        {
            if (ended) return;
            if (!stopped)
            {
                stopped = true;
                Task.Run(async () =>
                {
                    if (Interrupt(pid)) await Task.Delay(12000);
                    End();
                });
                return;
            }
        }
        End();
    }

    /// At once, for when the app quits.
    public void End()
    {
        lock (gate)
        {
            if (ended) return;
            stopped = true;
            TerminateJobObject(job, 143);
        }
    }

    /// While this process ignores Ctrl-C, one that it starts would ignore it, too.
    static readonly object Consoles = new();

    /// Presses Ctrl-C in the command's own, invisible console.
    static bool Interrupt(int pid)
    {
        lock (Consoles)
        {
            // A process has one console at a time; the app has none, a test may.
            if (!AttachConsole(pid)) return false;
            SetConsoleCtrlHandler(0, true);
            bool sent = GenerateConsoleCtrlEvent(0, 0);
            Thread.Sleep(150);
            FreeConsole();
            SetConsoleCtrlHandler(0, false);
            return sent;
        }
    }

    /// The console window of a process: a console's own, or in Windows Terminal a hidden one
    /// that the terminal's window owns. Zero when it has none.
    public static nint ConsoleWindowOf(int pid)
    {
        lock (Consoles)
        {
            // A Ctrl-C in that console meanwhile is not for the app.
            SetConsoleCtrlHandler(0, true);
            bool attached = false;
            try { return (attached = AttachConsole(pid)) ? GetConsoleWindow() : 0; }
            // Only a console it took: one of its own (a test's) stays.
            finally { if (attached) FreeConsole(); SetConsoleCtrlHandler(0, false); }
        }
    }

    /// While it runs, the app's end is its end as well.
    void EndWithApp(bool ends)
    {
        var limits = new byte[nint.Size == 8 ? 144 : 112];
        BitConverter.TryWriteBytes(limits.AsSpan(16), ends ? 0x2000u : 0u);
        SetInformationJobObject(job, 9, limits, limits.Length);
    }

    /// PowerShell 7 when it is installed, else the one that comes with Windows.
    public static string FindShell()
    {
        var seven = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries).Select(folder => Path.Combine(folder.Trim('"'), "pwsh.exe"))
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"PowerShell\7\pwsh.exe")).FirstOrDefault(File.Exists);
        return seven ?? Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    }

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AttachConsole(int pid);
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool FreeConsole();
    [LibraryImport("kernel32.dll")]
    private static partial nint GetConsoleWindow();
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetConsoleCtrlHandler(nint handler, [MarshalAs(UnmanagedType.Bool)] bool add);
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GenerateConsoleCtrlEvent(uint kind, uint group);
    [LibraryImport("kernel32.dll", SetLastError = true)]
    private static partial nint CreateJobObjectW(nint security, nint name);
    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AssignProcessToJobObject(nint job, nint process);
    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool TerminateJobObject(nint job, uint code);
    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetInformationJobObject(nint job, int kind, byte[] information, int size);
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseHandle(nint handle);
}
