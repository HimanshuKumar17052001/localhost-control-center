using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Lcc;

public enum AgentKind { ClaudeCode, Codex, Gemini }

/// A coding agent that runs now, found by its process: which one, in which folder, since when.
public sealed record AgentProcess(AgentKind Kind, int Pid, string? Folder, DateTime Started)
{
    public string Name => Kind switch { AgentKind.ClaudeCode => "Claude Code", AgentKind.Codex => "Codex", _ => "Gemini CLI" };
}

/// Finds coding agents by watching processes. It only reads: nothing is installed into an
/// agent's settings, and nothing is sent to one.
public static partial class Agents
{
    const uint QueryLimited = 0x1000, QueryAndRead = 0x0400 | 0x0010;
    static readonly HashSet<string> Runtimes = new(StringComparer.OrdinalIgnoreCase) { "node", "bun", "deno" };

    /// Which agent a program is, from its name and, for one that runs a script, the script.
    public static AgentKind? Kind(string program, string? commandLine)
    {
        var name = Path.GetFileNameWithoutExtension(program).ToLowerInvariant();
        var line = (commandLine ?? "").Replace('\\', '/').ToLowerInvariant();
        switch (name)
        {
            // The Claude desktop app is a claude.exe too, with many helpers ("--type=renderer").
            case "claude": return line.Contains("--type=", StringComparison.Ordinal) || line.Contains("/anthropicclaude/", StringComparison.Ordinal) || line.Contains("/windowsapps/", StringComparison.Ordinal) ? null : AgentKind.ClaudeCode;
            case "codex": return AgentKind.Codex;
            case "gemini": return AgentKind.Gemini;
        }
        if (!Runtimes.Contains(name)) return null;
        if (line.Contains("@anthropic-ai/claude-code/", StringComparison.Ordinal)) return AgentKind.ClaudeCode;
        if (line.Contains("@openai/codex/", StringComparison.Ordinal)) return AgentKind.Codex;
        if (line.Contains("@google/gemini-cli/", StringComparison.Ordinal)) return AgentKind.Gemini;
        return null;
    }

    /// The user's own agents that run now. One started by another of the same kind (the
    /// script that starts Codex's program) counts once.
    public static List<AgentProcess> Scan()
    {
        var found = new List<(AgentProcess Agent, int Parent)>();
        foreach (var process in Process.GetProcesses())
        {
            using (process)
            {
                string name;
                try { name = process.ProcessName; } catch (InvalidOperationException) { continue; }
                if (!Runtimes.Contains(name) && name.ToLowerInvariant() is not ("claude" or "codex" or "gemini")) continue;
                var handle = OpenProcess(QueryLimited, false, process.Id);
                if (handle == 0) continue;
                try
                {
                    if (!PortTable.IsMine(handle) || Kind(name, PortTable.CommandLine(handle)) is not { } kind) continue;
                    DateTime started;
                    try { started = process.StartTime.ToUniversalTime(); } catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception) { continue; }
                    found.Add((new AgentProcess(kind, process.Id, Folder(process.Id), started), Parent(handle)));
                }
                finally { CloseHandle(handle); }
            }
        }
        return Distinct(found);
    }

    /// Drops an agent whose parent is an agent of the same kind.
    public static List<AgentProcess> Distinct(List<(AgentProcess Agent, int Parent)> found) =>
        found.Where(item => !found.Any(other => other.Agent.Pid == item.Parent && other.Agent.Kind == item.Agent.Kind))
            .Select(item => item.Agent).OrderBy(item => item.Started).ToList();

    /// The process itself and those above it, nearest first: the terminal or editor an agent
    /// runs in is among them. A parent's number that a later process got again is not its
    /// parent, so each must have started before the one below it.
    public static List<int> Ancestors(int pid, int most = 12)
    {
        var list = new List<int> { pid };
        var started = StartOf(pid);
        while (list.Count < most && started is not null)
        {
            var handle = OpenProcess(QueryLimited, false, list[^1]);
            if (handle == 0) break;
            int parent;
            try { parent = Parent(handle); } finally { CloseHandle(handle); }
            if (parent <= 4 || list.Contains(parent) || StartOf(parent) is not { } before || before > started) break;
            started = before;
            list.Add(parent);
        }
        return list;
    }

    static DateTime? StartOf(int pid)
    {
        try { using var process = Process.GetProcessById(pid); return process.StartTime; }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { return null; }
    }

    /// The folder a process works in, read from its own memory: Windows has no other way.
    /// Null when it can't be read.
    public static string? Folder(int pid)
    {
        if (nint.Size != 8) return null;
        var handle = OpenProcess(QueryAndRead, false, pid);
        if (handle == 0) return null;
        var information = Marshal.AllocHGlobal(6 * nint.Size);
        try
        {
            if (NtQueryInformationProcess(handle, 0, information, 6 * nint.Size, out _) != 0) return null;
            // The PEB's process parameters; their current folder is a UNICODE_STRING at 0x38.
            var peb = Marshal.ReadIntPtr(information, nint.Size);
            if (Read(handle, peb + 0x20, 8) is not { } parameters) return null;
            if (Read(handle, (nint)BitConverter.ToInt64(parameters) + 0x38, 16) is not { } folder) return null;
            int length = BitConverter.ToUInt16(folder, 0);
            if (length is 0 or > 32_000) return null;
            if (Read(handle, (nint)BitConverter.ToInt64(folder, 8), length) is not { } characters) return null;
            var path = System.Text.Encoding.Unicode.GetString(characters);
            return path.Length > 3 ? path.TrimEnd('\\') : path;
        }
        catch (Exception error) when (error is ArgumentException or OverflowException) { return null; }
        finally
        {
            Marshal.FreeHGlobal(information);
            CloseHandle(handle);
        }
    }

    static byte[]? Read(nint process, nint address, int size)
    {
        var buffer = new byte[size];
        return ReadProcessMemory(process, address, buffer, size, out var read) && read == size ? buffer : null;
    }

    static int Parent(nint process)
    {
        var information = Marshal.AllocHGlobal(6 * nint.Size);
        try { return NtQueryInformationProcess(process, 0, information, 6 * nint.Size, out _) == 0 ? (int)Marshal.ReadIntPtr(information, 5 * nint.Size) : 0; }
        finally { Marshal.FreeHGlobal(information); }
    }

    [LibraryImport("kernel32.dll")]
    private static partial nint OpenProcess(uint access, [MarshalAs(UnmanagedType.Bool)] bool inherit, int pid);
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseHandle(nint handle);
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool ReadProcessMemory(nint process, nint address, [Out] byte[] buffer, nint size, out nint read);
    [LibraryImport("ntdll.dll")]
    private static partial int NtQueryInformationProcess(nint process, int information, nint buffer, int size, out int needed);
}
