namespace Lcc.App;

/// Ports beyond the list: tunnels that ended by themselves, the names the user gave ports,
/// who last held each, and who holds the port a failed command wanted.
sealed partial class Model
{
    PortBook? book;
    readonly TunnelWatch tunnelWatch = new();
    /// The folders of the user's own listeners, read once for each while it runs.
    readonly Dictionary<int, (DateTime? Started, string? Folder)> portFolders = [];
    DateTime bookSaved;
    bool notesPorts;

    /// Where the port names and the disk's state are kept: the app's folder.
    public void StartPortsAndDisk(string folder)
    {
        book = new PortBook(folder);
        // For a test on a disk that isn't full.
        diskWatch = new DiskWatch(folder, double.TryParse(Environment.GetEnvironmentVariable("LCC_DISK_WARN_BELOW"), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var below) ? below : DiskWatch.WarnBelow);
    }

    public List<Tunnel> RunningTunnels => tunnelWatch.Running;
    public List<StoppedTunnel> StoppedTunnels => tunnelWatch.Stopped;
    public string? PortName(int port) => book?.Name(port);
    public List<(int Port, PortHolder Holder)> RecentlyFreed => book is null || Ports is null ? [] : book.RecentlyFreed(Ports.Select(port => port.Port), DateTime.UtcNow);

    /// After each scan: who holds what, and which tunnels ended by themselves.
    async void NotePorts(List<Listener> ports)
    {
        if (notesPorts) return;
        notesPorts = true;
        try
        {
            var known = portFolders.ToDictionary(item => item.Key, item => item.Value);
            var (tunnels, folders) = await Task.Run(() =>
            {
                // Read off the window's thread: each is a look into the process's memory.
                foreach (var port in ports.Where(port => port.Owner == Owner.Mine).DistinctBy(port => port.Pid))
                    if (!known.TryGetValue(port.Pid, out var seen) || seen.Started != port.Started) known[port.Pid] = (port.Started, Agents.Folder(port.Pid));
                foreach (var gone in known.Keys.Where(pid => !ports.Any(port => port.Pid == pid)).ToList()) known.Remove(gone);
                return (Lcc.Tunnels.Find(ports), known);
            });
            portFolders.Clear();
            foreach (var (pid, value) in folders) portFolders[pid] = value;
            var now = DateTime.UtcNow;
            if (book is not null && (book.Record(ports, folders.ToDictionary(item => item.Key, item => item.Value.Folder), now) || now - bookSaved > TimeSpan.FromMinutes(5)))
            {
                bookSaved = now;
                var saving = book;
                _ = Task.Run(saving.Snapshot());
            }
            int before = tunnelWatch.Stopped.Count;
            var ended = tunnelWatch.Update(tunnels, pid => folders.GetValueOrDefault(pid).Folder, RunBox.Runs.Select(run => run.Command), now);
            foreach (var tunnel in ended)
                Say(new Toast($"{tunnel.KindLabel} {tunnel.Target} {tunnel.PortsLabel} stopped", null, "It ended by itself. Restart it from Ports.", ToastKind.Failed, Section: "Ports"));
            if (ended.Count > 0 || before != tunnelWatch.Stopped.Count) Changed?.Invoke();
        }
        // Only something more to show: the list must not fail for it.
        catch (Exception) { }
        finally { notesPorts = false; }
    }

    /// Stops a tunnel: its end is no news then.
    public void StopTunnel(Tunnel tunnel)
    {
        if (Ports?.FirstOrDefault(port => port.Pid == tunnel.Pid) is not { } listener) return;
        tunnelWatch.Explain(tunnel.CommandLine, DateTime.UtcNow);
        Stop(listener);
    }

    /// The same command line again, in a new terminal window in its old folder.
    public void RestartTunnel(StoppedTunnel stopped)
    {
        var folder = stopped.Folder is { } old && Folders.Exists(old) ? old : Folders.Home;
        if (Terminal.Open(Lcc.Tunnels.PowerShellCommand(stopped.Tunnel.CommandLine), folder, System.IO.Path.Combine(dataFolder, "guard"), RunBox.Prepare) is { } problem) Notice = problem;
        else tunnelWatch.Dismiss(stopped);
        Changed?.Invoke();
    }

    public void DismissTunnel(StoppedTunnel stopped)
    {
        if (tunnelWatch.Dismiss(stopped)) Changed?.Invoke();
    }

    /// Empty text takes the name away.
    public void NamePort(int port, string text)
    {
        if (book is null || !book.SetName(port, text)) return;
        var saving = book;
        _ = Task.Run(saving.Snapshot());
        Changed?.Invoke();
    }

    /// The toast for a command of the run box that ended: when it failed and another
    /// program held the port it wanted, that says why, instead of only that it failed.
    public void SayFinished(Run run, Toast? toast)
    {
        if (run.State == RunState.Finished && run.Code != 0) SayWithPort(run.Command, run.Folder, run.Started, run.Code, toast);
        else if (toast is not null) Say(toast);
    }

    /// The same for a command typed in a terminal, which the PowerShell hook reported. A
    /// quick failure is sent only for this, with no toast of its own.
    void SayFinished(CommandEvent command, Toast? toast)
    {
        if (command.ExitCode is not (0 or 130) && command.Folder is { } folder) SayWithPort(command.Command, folder, command.FinishedAt - TimeSpan.FromSeconds(command.Duration), command.ExitCode, toast);
        else if (toast is not null) Say(toast);
    }

    async void SayWithPort(string command, string folder, DateTime started, int code, Toast? toast)
    {
        try
        {
            var clash = await Task.Run(() =>
            {
                var hints = PortHints.For(command, name => Files.Small(System.IO.Path.Combine(folder, name), 1_000_000));
                return hints.Count == 0 ? null : PortClashes.Find(hints, PortTable.Scan(), started, Environment.ProcessId);
            });
            if (clash is not null)
            {
                var said = PortClashes.Toast(clash, code, DateTime.UtcNow);
                Say(said);
                // The panel is open: no toast, so the panel says it.
                if (IsOpen) { Notice = $"{said.Title}: {said.Detail}. It can be stopped in Ports."; Changed?.Invoke(); }
                return;
            }
        }
        catch (Exception) { }
        if (toast is not null) Say(toast);
    }
}
