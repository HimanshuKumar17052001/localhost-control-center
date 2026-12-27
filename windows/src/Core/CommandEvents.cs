using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;

namespace Lcc;

/// A command typed in one of the user's PowerShell windows that has finished, as the hook
/// (ShellHook.Script) reports it: long ones and failed ones. The same fields as the Mac's
/// CommandEvent.swift:
/// `{"type":"command_finished","command":"npm test","exit_code":1,"duration":12.5,
///   "cwd":"C:\\code\\shop","term_program":"Windows Terminal","shell":"pwsh 7.5.0","shell_pid":4242,"finished_at":1733900000.5}`
/// Optional: `"quick":true` and `"resolved":"..."` (the commands with their aliases resolved).
public sealed record CommandEvent(string Command, int ExitCode, double Duration, string? Folder, DateTime FinishedAt)
{
    /// Local identity for the list; not part of what the hook sends.
    public Guid Id { get; } = Guid.NewGuid();
    public string? Terminal { get; init; }
    public string? Shell { get; init; }
    public int? ShellPid { get; init; }
    /// Shorter than the hook's threshold, sent only because the command may hold a port:
    /// it matters only if that port is really taken.
    public bool Quick { get; init; }
    /// The commands with PowerShell's aliases resolved, as only that shell knows them:
    /// `k delete pod x` is `kubectl delete pod x` there.
    public string? Resolved { get; init; }

    public bool Succeeded => ExitCode == 0;
    /// 130, as on the Mac: stopped with Ctrl-C, usually on purpose (a server, a watcher).
    /// Listed as interrupted, never toasted.
    public bool WasInterrupted => ExitCode == 130;
    /// Copy only, never Re-run: it may change a cluster, also behind an alias.
    public bool ChangesCluster => ClusterRule.TextChanges(Command) || (Resolved is { } resolved && ClusterRule.TextChanges(resolved));
}

/// Sent by the hook at a shell's first prompt and when its AWS_PROFILE or KUBECONFIG
/// changes, so the app knows the newest shell's. Empty values are null.
public sealed record ShellEnvEvent(string? AwsProfile, string? Kubeconfig, int? ShellPid);

/// Reads the hook's lines. Anything else, too long or malformed, is dropped.
public static class CommandEventReader
{
    public const int MaxLineBytes = 64 * 1024, MaxCommandLength = 2000, MaxFolderLength = 4096;

    /// A command_finished or a shell_env, or null.
    public static object? Read(string line)
    {
        if (Encoding.UTF8.GetByteCount(line) > MaxLineBytes) return null;
        line = line.Trim();
        if (line.Length == 0 || line[0] != '{') return null;
        try
        {
            using var document = JsonDocument.Parse(line, new JsonDocumentOptions { MaxDepth = 4 });
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            return Text(root, "type") switch
            {
                "command_finished" => Command(root),
                "shell_env" => new ShellEnvEvent(Cut(Text(root, "aws_profile"), 128), Cut(Text(root, "kubeconfig"), MaxFolderLength), Whole(root, "shell_pid")),
                _ => null,
            };
        }
        catch (JsonException) { return null; }
    }

    static CommandEvent? Command(JsonElement root)
    {
        if (Text(root, "command") is not { } command || Whole(root, "exit_code") is not { } code) return null;
        if (!root.TryGetProperty("duration", out var time) || time.ValueKind != JsonValueKind.Number || !time.TryGetDouble(out double duration) || !double.IsFinite(duration) || duration < 0) return null;
        var finished = DateTime.UtcNow;
        if (root.TryGetProperty("finished_at", out var at) && at.ValueKind == JsonValueKind.Number && at.TryGetDouble(out double seconds) && double.IsFinite(seconds) && seconds is > 0 and < 32503680000)
            finished = DateTime.UnixEpoch.AddSeconds(seconds);
        return new CommandEvent(command.Length > MaxCommandLength ? command[..MaxCommandLength] : command, code, duration, Cut(Text(root, "cwd"), MaxFolderLength), finished)
        {
            Terminal = Cut(Text(root, "term_program"), 64),
            Shell = Cut(Text(root, "shell"), 64),
            ShellPid = Whole(root, "shell_pid"),
            Quick = root.TryGetProperty("quick", out var quick) && quick.ValueKind == JsonValueKind.True,
            Resolved = Cut(Text(root, "resolved"), MaxCommandLength * 2),
        };
    }

    static string? Text(JsonElement root, string name) => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    static int? Whole(JsonElement root, string name) => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out int number) ? number : null;

    static string? Cut(string? text, int length) => string.IsNullOrEmpty(text) ? null : text.Length > length ? text[..length] : text;

    /// The toast for a reported command: the hook already left out what was quick. A
    /// command stopped with Ctrl-C, or sent only for its port, says nothing.
    public static Toast? Toast(CommandEvent command)
    {
        if (command.Quick || command.WasInterrupted) return null;
        var program = Toasts.Program(command.Command);
        var took = TimeSpan.FromSeconds(command.Duration);
        // The folder's name only: a toast may be seen on a shared screen.
        var place = command.Folder?.TrimEnd('\\', '/') is { Length: > 0 } folder && folder[(folder.LastIndexOfAny(['\\', '/']) + 1)..] is { Length: > 0 } name ? $" in {name}" : "";
        return command.Succeeded
            ? new Toast($"{program} is done", null, $"in {Toasts.Words(took)}{place}", ToastKind.Done, Section: "Commands")
            : new Toast($"{program} failed", $"exit {command.ExitCode}", $"after {Toasts.Words(took)}{place}", ToastKind.Failed, Section: "Commands");
    }
}

/// The named pipe the hook writes to. Only this user may open it, and its name is new at
/// every start and kept in a file only this user can read (in the app's folder, under
/// %LOCALAPPDATA%): pipe names are seen by every user of the PC, and another one could
/// otherwise make a pipe of that name first and read the commands. The app also never
/// shares a name: the first instance is made with FirstPipeInstance, and one instance
/// always waits, so the name stays the app's while it runs.
public sealed class CommandEventServer : IDisposable
{
    public const int MaxBytesPerConnection = 256 * 1024, Instances = 4;
    const string Prefix = "LocalhostControlCenter-";

    readonly string nameFile;
    readonly Action<object> received;
    readonly CancellationTokenSource stop = new();
    string? name;

    /// `received` gets a CommandEvent or a ShellEnvEvent, on a background thread.
    public CommandEventServer(string dataFolder, Action<object> received)
    {
        nameFile = NameFile(dataFolder);
        this.received = received;
    }

    /// Where the pipe's name is written; the hook reads it.
    public static string NameFile(string dataFolder) => Path.Combine(dataFolder, "events.pipe");

    /// What a name looks like: the hook takes nothing else.
    public static bool IsName(string text) => text.Length == Prefix.Length + 32 && text.StartsWith(Prefix, StringComparison.Ordinal) && text[Prefix.Length..].All(Uri.IsHexDigit);

    /// Starts listening. Returns what went wrong; the rest of the app goes on without it.
    public string? Start()
    {
        if (name is not null) return null;
        var candidate = Prefix + Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
        NamedPipeServerStream first;
        try { first = Create(candidate, true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or PlatformNotSupportedException) { return $"Could not listen for commands from PowerShell: {error.Message}"; }
        name = candidate;
        if (WriteName() is { } problem)
        {
            first.Dispose();
            name = null;
            return problem;
        }
        _ = Task.Run(() => Listen(first));
        return null;
    }

    /// Writes the pipe's name where the hook reads it. Again after a new version that did
    /// not work went away: it had written its own name there.
    public string? WriteName()
    {
        if (name is null) return null;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(nameFile)!);
            File.WriteAllText(nameFile + ".new", name);
            File.Move(nameFile + ".new", nameFile, true);
            return null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return $"Could not write {nameFile}: {error.Message}"; }
    }

    /// Only this user, for reading, writing and making the next instance.
    static NamedPipeServerStream Create(string name, bool first)
    {
        var security = new PipeSecurity();
        var me = WindowsIdentity.GetCurrent().User!;
        security.SetOwner(me);
        security.SetAccessRuleProtection(true, false);
        security.AddAccessRule(new PipeAccessRule(me, PipeAccessRights.FullControl, AccessControlType.Allow));
        var options = PipeOptions.Asynchronous | (first ? PipeOptions.FirstPipeInstance : 0);
        return NamedPipeServerStreamAcl.Create(name, PipeDirection.In, Instances, PipeTransmissionMode.Byte, options, 0, 0, security);
    }

    async Task Listen(NamedPipeServerStream? waiting)
    {
        try
        {
            while (!stop.IsCancellationRequested && waiting is not null)
            {
                try { await waiting.WaitForConnectionAsync(stop.Token); }
                catch (Exception error) when (error is OperationCanceledException or IOException or ObjectDisposedException)
                {
                    waiting.Dispose();
                    waiting = stop.IsCancellationRequested ? null : await Next();
                    continue;
                }
                var connected = waiting;
                // The next one waits before this one is read: the name never goes free.
                waiting = await Next();
                _ = Task.Run(() => Read(connected));
            }
        }
        // Commands from PowerShell are something more to show: the app goes on without them.
        catch (Exception) { }
        finally { waiting?.Dispose(); }

        async Task<NamedPipeServerStream?> Next()
        {
            for (int attempt = 0; attempt < 100 && !stop.IsCancellationRequested; attempt++)
            {
                try { return Create(name!, false); }
                // All instances are busy: one of them ends soon.
                catch (IOException) { await Task.Delay(100); }
            }
            return null;
        }
    }

    /// Lines until the hook closes the pipe, up to a limit, for at most a few seconds.
    async Task Read(NamedPipeServerStream pipe)
    {
        using (pipe)
        using (var limit = CancellationTokenSource.CreateLinkedTokenSource(stop.Token))
        {
            limit.CancelAfter(TimeSpan.FromSeconds(3));
            var bytes = new List<byte>();
            var buffer = new byte[8192];
            try
            {
                for (int count; bytes.Count < MaxBytesPerConnection && (count = await pipe.ReadAsync(buffer, limit.Token)) > 0;)
                    bytes.AddRange(buffer.AsSpan(0, Math.Min(count, MaxBytesPerConnection - bytes.Count)).ToArray());
            }
            catch (Exception error) when (error is OperationCanceledException or IOException or ObjectDisposedException) { }
            foreach (var line in Encoding.UTF8.GetString(bytes.ToArray()).Split('\n'))
            {
                // A line cut off at the limit is not read.
                if (CommandEventReader.Read(line) is { } item)
                    try { received(item); } catch (Exception) { }
            }
        }
    }

    public void Dispose()
    {
        stop.Cancel();
        // Shells look for nothing once the app is gone, instead of waiting for it.
        try { if (name is not null && File.Exists(nameFile) && File.ReadAllText(nameFile).Trim() == name) File.Delete(nameFile); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
