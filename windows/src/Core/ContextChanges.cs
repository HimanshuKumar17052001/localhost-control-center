using System.Diagnostics;
using System.Text;

namespace Lcc;

/// Switching the kubectl context, as on the Mac: `kubectl config use-context`, so kubectl's
/// own rules decide which file changes. It writes the kubeconfig on this PC and asks no
/// cluster anything.
public static class KubeSwitch
{
    /// kubectl.exe from PATH, from folders written in full only (a kubectl.exe in the
    /// current folder or in Downloads is not for running), never the run box's stand-in.
    public static string? FindKubectl(string? path, string? standIns = null)
    {
        var folders = (path ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(folder => folder.Trim('"'))
            .Where(folder => folder.Length > 0 && Path.IsPathFullyQualified(folder) && (standIns is null || !Path.GetFullPath(folder).StartsWith(Path.GetFullPath(standIns), StringComparison.OrdinalIgnoreCase)));
        return folders.Select(folder => Path.Combine(folder, "kubectl.exe")).FirstOrDefault(File.Exists);
    }

    /// Returns what went wrong.
    public static async Task<string?> To(string context, string? kubeconfig, string? standIns)
    {
        // Off the window's thread: a folder of the PATH may be on a network drive.
        if (await Task.Run(() => FindKubectl(Environment.GetEnvironmentVariable("PATH") + ";" + UserVariables.Get("PATH"), standIns)) is not { } kubectl) return "kubectl was not found on the PATH.";
        var start = new ProcessStartInfo(kubectl) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true, RedirectStandardOutput = true, RedirectStandardInput = true, StandardErrorEncoding = new UTF8Encoding(false) };
        // After --, a name that starts with a dash is still a name.
        foreach (var argument in (string[])["config", "use-context", "--", context]) start.ArgumentList.Add(argument);
        // The same files the panel reads.
        if (kubeconfig is not null) start.Environment["KUBECONFIG"] = kubeconfig; else start.Environment.Remove("KUBECONFIG");
        try
        {
            using var process = Process.Start(start)!;
            process.StandardInput.Close();
            var errors = process.StandardError.ReadToEndAsync();
            _ = process.StandardOutput.ReadToEndAsync();
            // kubectl takes a while to start the first time on some PCs (on Arm, say).
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(45));
            try { await process.WaitForExitAsync(limit.Token); }
            catch (OperationCanceledException) { try { process.Kill(true); } catch (Exception) { } return "kubectl took too long."; }
            var message = (await errors).Trim();
            return process.ExitCode == 0 ? null : message.Length > 0 ? message : $"kubectl exited with {process.ExitCode}.";
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException or InvalidOperationException) { return $"Could not run kubectl: {error.Message}"; }
    }
}

/// When temporary AWS credentials are about to run out, and when they have, as on the Mac:
/// once at 5 minutes and once at the end, for each expiry time. "Expired" only for one that
/// was seen valid, so an old session found at launch says nothing.
public sealed class AwsAlerts
{
    public static readonly TimeSpan Warning = TimeSpan.FromMinutes(5);
    readonly HashSet<(string, DateTime)> warned = [], ended = [], valid = [];

    public Toast? Tick(AwsStatus? status, DateTime now)
    {
        if (status is not { IsTemporary: true, Expires: { } expires } || status.Left(now) is not { } left) return null;
        var key = (status.Profile, expires);
        if (left > TimeSpan.Zero) valid.Add(key);
        // Names stay out of a toast, which a shared screen shows: the panel has them.
        if (left > TimeSpan.Zero && left <= Warning && warned.Add(key))
            return new Toast($"AWS session: {status.Remaining(now)}", null, status.LoginCommand is null ? "Get new credentials before then" : "Copy login in the panel to sign in again", ToastKind.Warning, Section: "Context");
        if (left <= TimeSpan.Zero && valid.Contains(key) && ended.Add(key))
            return new Toast("AWS session expired", null, status.LoginCommand is null ? "Get new credentials to go on" : "Copy login in the panel to sign in again", ToastKind.Failed, Section: "Context");
        return null;
    }
}
