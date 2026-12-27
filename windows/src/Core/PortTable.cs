using System.Diagnostics;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace Lcc;

public enum Owner
{
    /// Started by this user: can be stopped.
    Mine,
    /// Windows itself.
    System,
    /// Docker's and WSL's port forwarders: ending one breaks every container.
    Runtime,
    /// Another user's, or one this user may not look into.
    Other,
}

/// `Loopback`: bound only to 127.0.0.1 or ::1, so only this PC reaches it.
public sealed record Listener(int Port, int Pid, string Program, bool OnNetwork, Owner Owner, DateTime? Started, string? CommandLine, bool Loopback = false)
{
    /// Where Windows hands out ports for a moment's use (49152 and up): listed last.
    public const int EphemeralStart = 49152;
    public bool IsEphemeral => Port >= EphemeralStart;

    /// What the program was started with, after its own name.
    public string? Arguments
    {
        get
        {
            var line = CommandLine?.Trim() ?? "";
            int end = line.StartsWith('"') ? line.IndexOf('"', 1) + 1 : line.IndexOf(' ');
            var rest = end > 0 && end < line.Length ? line[end..].Trim() : "";
            return rest.Length == 0 ? null : rest;
        }
    }
}

/// Every listening TCP port with its program, from Windows' own table. It needs no
/// administrator rights, also for the ports of other users.
public static partial class PortTable
{
    static readonly HashSet<string> SystemPrograms = new(StringComparer.OrdinalIgnoreCase) { "System", "Idle", "svchost", "lsass", "services", "wininit", "spoolsv", "smss", "csrss", "vmms", "vmcompute", "dasHost" };
    static readonly HashSet<string> Runtimes = new(StringComparer.OrdinalIgnoreCase) { "com.docker.backend", "com.docker.build", "dockerd", "docker-proxy", "vpnkit", "wslrelay", "wslhost", "podman", "gvproxy", "win-sshproxy" };

    public static List<Listener> Scan()
    {
        var found = new Dictionary<(int Port, int Pid), (bool OnNetwork, bool Loopback)>();
        // Addresses and ports are in network order; 0 is every address. 127.x.x.x has 127 in
        // its first byte, ::1 is fifteen zeros and a one.
        Read(2, 24, row => (Marshal.ReadInt32(row, 8), Marshal.ReadInt32(row, 20), Marshal.ReadInt32(row, 4) == 0, Marshal.ReadByte(row, 4) == 127));
        Read(23, 56, row => (Marshal.ReadInt32(row, 20), Marshal.ReadInt32(row, 52), Marshal.ReadInt64(row, 0) == 0 && Marshal.ReadInt64(row, 8) == 0,
            Marshal.ReadInt64(row, 0) == 0 && Marshal.ReadInt32(row, 8) == 0 && Marshal.ReadInt32(row, 12) == 0x01000000));
        var programs = found.Keys.Select(key => key.Pid).Distinct().ToDictionary(pid => pid, Describe);
        return found.Select(item =>
        {
            var (name, owner, started, line) = programs[item.Key.Pid];
            return new Listener(item.Key.Port, item.Key.Pid, name, item.Value.OnNetwork, owner, started, line, item.Value.Loopback);
        }).OrderBy(item => item.Port).ThenBy(item => item.Pid).ToList();

        void Read(int family, int rowSize, Func<nint, (int Port, int Pid, bool OnNetwork, bool Loopback)> read)
        {
            // The table may grow between the two calls.
            for (int attempt = 0, size = 0; attempt < 5; attempt++)
            {
                _ = GetExtendedTcpTable(0, ref size, false, family, 3, 0);
                var table = Marshal.AllocHGlobal(size += 2048);
                try
                {
                    if (GetExtendedTcpTable(table, ref size, false, family, 3, 0) != 0) continue;
                    for (int i = 0, count = Marshal.ReadInt32(table); i < count; i++)
                    {
                        var (port, pid, onNetwork, loopback) = read(table + 4 + i * rowSize);
                        var key = ((int)(ushort)IPAddress.NetworkToHostOrder((short)port), pid);
                        // Loopback only while every address it listens on is.
                        found[key] = found.TryGetValue(key, out var seen) ? (seen.OnNetwork || onNetwork, seen.Loopback && loopback) : (onNetwork, loopback);
                    }
                    return;
                }
                finally { Marshal.FreeHGlobal(table); }
            }
        }
    }

    static (string Name, Owner Owner, DateTime? Started, string? CommandLine) Describe(int pid)
    {
        if (pid <= 4) return ("System", Owner.System, null, null);
        string name = $"pid {pid}";
        DateTime? started = null;
        int session = -1;
        try
        {
            using var process = Process.GetProcessById(pid);
            name = process.ProcessName;
            session = process.SessionId;
            started = process.StartTime;
        }
        catch { /* Gone meanwhile, or not ours to look into: what is known so far stays. */ }
        if (Runtimes.Contains(name)) return (name, Owner.Runtime, started, null);
        if (SystemPrograms.Contains(name)) return (name, Owner.System, null, null);
        var handle = OpenProcess(0x1000, false, pid);
        if (handle == 0) return (name, session == 0 ? Owner.System : Owner.Other, null, null);
        try { return (name, IsMine(handle) ? Owner.Mine : Owner.Other, started, CommandLine(handle)); }
        finally { CloseHandle(handle); }
    }

    internal static bool IsMine(nint process)
    {
        if (!OpenProcessToken(process, 8, out var token)) return false;
        try
        {
            using var owner = new WindowsIdentity(token);
            using var me = WindowsIdentity.GetCurrent();
            return owner.User is not null && owner.User == me.User;
        }
        catch { return false; }
        finally { CloseHandle(token); }
    }

    internal static string? CommandLine(nint process)
    {
        _ = NtQueryInformationProcess(process, 60, 0, 0, out int size);
        if (size is <= 0 or > 100_000) return null;
        var buffer = Marshal.AllocHGlobal(size);
        try
        {
            if (NtQueryInformationProcess(process, 60, buffer, size, out _) != 0) return null;
            // UNICODE_STRING: the length in bytes, up to 65534, then a pointer.
            return Marshal.PtrToStringUni(Marshal.ReadIntPtr(buffer, nint.Size), (ushort)Marshal.ReadInt16(buffer) / 2);
        }
        // Only something more to show: the list must not fail for it.
        catch { return null; }
        finally { Marshal.FreeHGlobal(buffer); }
    }

    /// Ends the program behind a port, after checking that it is still the one that was
    /// shown: the same process, started at the same time, on the same port. Returns what
    /// went wrong.
    public static string? Stop(Listener shown)
    {
        if (shown.Owner != Owner.Mine || shown.Started is null) return $"{shown.Program} is not yours to stop.";
        var now = Scan().FirstOrDefault(item => item.Pid == shown.Pid && item.Port == shown.Port);
        if (now is null || now.Started != shown.Started) return $"{shown.Program} no longer listens on {shown.Port}.";
        try
        {
            using var process = Process.GetProcessById(shown.Pid);
            process.Kill();
            return process.WaitForExit(3000) ? null : $"{shown.Program} is still running.";
        }
        catch (Exception error) { return $"Could not stop {shown.Program}: {error.Message}"; }
    }

    [LibraryImport("iphlpapi.dll")]
    private static partial uint GetExtendedTcpTable(nint table, ref int size, [MarshalAs(UnmanagedType.Bool)] bool order, int family, int tableClass, uint reserved);
    [LibraryImport("kernel32.dll")]
    private static partial nint OpenProcess(uint access, [MarshalAs(UnmanagedType.Bool)] bool inherit, int pid);
    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CloseHandle(nint handle);
    [LibraryImport("advapi32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool OpenProcessToken(nint process, uint access, out nint token);
    [LibraryImport("ntdll.dll")]
    private static partial int NtQueryInformationProcess(nint process, int information, nint buffer, int size, out int needed);
}
