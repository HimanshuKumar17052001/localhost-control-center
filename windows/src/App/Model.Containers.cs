namespace Lcc.App;

/// Containers: their alerts while the panel is closed, and what they use, with their
/// details, while it is open.
sealed partial class Model
{
    static readonly TimeSpan StatsEvery = TimeSpan.FromSeconds(3), DetailsEvery = TimeSpan.FromSeconds(5), StatsTimeout = TimeSpan.FromSeconds(4);
    const int StatsAtOnce = 4, MaxMeasured = 24, InspectsPerRead = 6;

    readonly ContainerAlertTracker containerAlerts = new();
    readonly Dictionary<string, (StatsSample Sample, DateTime Taken)> samples = [];
    /// Containers of the toasts that are out, so a click on one acknowledges them.
    readonly List<(Toast Toast, string[] Ids)> toasted = [];
    bool readsStats, readsDetails, readsExits;
    DateTime statsRead, containerDetailsRead;
    string? appPipe;
    DockerApp? app;

    /// CPU and memory of running containers, measured only while the panel is open.
    public Dictionary<string, ContainerUsage> ContainerUsage { get; private set; } = [];
    /// Why each stopped container last stopped, from Docker inspect.
    public Dictionary<string, ContainerExit> ContainerExits { get; } = [];
    /// The container whose details are open, and what Docker said about it.
    public string? DetailsOf { get; private set; }
    public ContainerDetails? Details { get; private set; }
    public bool DetailsFailed { get; private set; }

    /// Docker Desktop or Podman Desktop, when the engine is theirs and it is installed.
    public DockerApp? DockerApp
    {
        get
        {
            if (docker.Pipe != appPipe) (appPipe, app) = (docker.Pipe, Lcc.DockerApp.Find(docker.Pipe));
            return app;
        }
    }

    /// Red in the bar: a container that needs someone, and nobody acknowledged.
    public bool ContainersNeedAttention => Containers?.Any(item => containerAlerts.NeedsAttention(item, DateTime.UtcNow)) == true;
    public bool IsContainerTroubled(Container container) => containerAlerts.IsTroubled(container.Id, DateTime.UtcNow);
    public bool CanAcknowledge(Container container) => containerAlerts.CanAcknowledge(container, DateTime.UtcNow);
    public bool IsAcknowledged(Container container) => containerAlerts.Acknowledged.Contains(container.Id);

    /// In place of ReadContainers: the list, the alerts it raises and, with the panel open,
    /// what the containers use. Docker not answering is no alert, and neither is what
    /// changed while it was gone.
    async Task ReadContainersAndAlerts()
    {
        if (readsContainers) return;
        readsContainers = true;
        try
        {
            List<Container>? list;
            try { list = await Task.Run(() => docker.List()); }
            catch (Exception) { list = null; }
            Containers = list;
            if (list is null) { containerAlerts.Reset(); return; }
            var now = DateTime.UtcNow;
            var alerts = containerAlerts.Ingest(list, now);
            foreach (var id in ContainerExits.Keys.Where(id => list.FirstOrDefault(item => item.Id == id) is not { IsRunning: false }).ToList()) ContainerExits.Remove(id);
            if (alerts.Count > 0)
            {
                // Why it stopped, if Docker says it in a second; else the toast has the code.
                var asked = alerts.Where(alert => alert.Kind != ContainerAlertKind.Unhealthy).Select(alert => alert.Id).Distinct().ToList();
                foreach (var (id, exit) in await Exits(asked, TimeSpan.FromSeconds(1))) ContainerExits[id] = exit;
                foreach (var (toast, ids) in ContainerToasts.For(alerts, ContainerExits))
                {
                    toasted.Add((toast, ids));
                    if (toasted.Count > 12) toasted.RemoveAt(0);
                    Say(toast);
                }
            }
            if (isOpen)
            {
                _ = ReadStats(list);
                _ = ReadDetails(false);
                _ = ReadStoppedExits(list);
            }
        }
        finally
        {
            readsContainers = false;
            Changed?.Invoke();
        }
    }

    /// Docker inspect for each, at most a few at once; those that don't answer in time are
    /// left out.
    async Task<List<(string Id, ContainerExit Exit)>> Exits(List<string> ids, TimeSpan timeout)
    {
        var found = await Task.WhenAll(ids.Select(async id => (Id: id, Details: await docker.Inspect(id, timeout))));
        return found.Where(item => item.Details is not null).Select(item => (item.Id, item.Details!.Exit)).ToList();
    }

    /// Why stopped containers stopped, for their rows: a few each time, those in a restart
    /// loop again each time, since their count goes up.
    async Task ReadStoppedExits(List<Container> list)
    {
        if (readsExits) return;
        readsExits = true;
        try
        {
            var missing = list.Where(item => !item.IsRunning && (item.State == "restarting" || !ContainerExits.ContainsKey(item.Id))).Take(InspectsPerRead).Select(item => item.Id).ToList();
            if (missing.Count == 0) return;
            foreach (var (id, exit) in await Exits(missing, TimeSpan.FromSeconds(2))) ContainerExits[id] = exit;
        }
        finally { readsExits = false; }
        Changed?.Invoke();
    }

    /// CPU needs two samples, so it shows from the second time on; until then, and when a
    /// sample doesn't come, the last value stays.
    async Task ReadStats(List<Container> list)
    {
        var now = DateTime.UtcNow;
        if (readsStats || now - statsRead < StatsEvery - TimeSpan.FromMilliseconds(300)) return;
        (readsStats, statsRead) = (true, now);
        try
        {
            var running = list.Where(item => item.IsRunning).Take(MaxMeasured).Select(item => item.Id).ToList();
            using var gate = new SemaphoreSlim(StatsAtOnce);
            var results = await Task.WhenAll(running.Select(async id =>
            {
                await gate.WaitAsync();
                try { return (Id: id, Sample: await docker.Stats(id, StatsTimeout)); }
                finally { gate.Release(); }
            }));
            now = DateTime.UtcNow;
            var usage = new Dictionary<string, ContainerUsage>();
            foreach (var (id, sample) in results)
            {
                if (sample is null) { if (ContainerUsage.TryGetValue(id, out var old)) usage[id] = old; continue; }
                // An old sample says nothing about now.
                var previous = samples.TryGetValue(id, out var last) && now - last.Taken < TimeSpan.FromMinutes(1) ? last.Sample : null;
                var next = ContainerStats.Usage(previous, sample);
                if (next.CpuPercent is null && ContainerUsage.TryGetValue(id, out var before)) next = next with { CpuPercent = before.CpuPercent };
                usage[id] = next;
                samples[id] = (sample, now);
            }
            foreach (var id in samples.Keys.Where(id => !running.Contains(id)).ToList()) samples.Remove(id);
            ContainerUsage = usage;
        }
        finally { readsStats = false; }
        Changed?.Invoke();
    }

    /// Opens or closes the details below a row; one at a time.
    public void ShowDetails(string? id)
    {
        if (DetailsOf == id) return;
        (DetailsOf, Details, DetailsFailed, containerDetailsRead) = (id, null, false, default);
        Changed?.Invoke();
        if (id is not null) _ = ReadDetails(true);
    }

    async Task ReadDetails(bool now)
    {
        if (DetailsOf is not { } id || readsDetails || (!now && DateTime.UtcNow - containerDetailsRead < DetailsEvery - TimeSpan.FromMilliseconds(300))) return;
        readsDetails = true;
        try
        {
            var details = await docker.Inspect(id, TimeSpan.FromSeconds(3));
            if (DetailsOf != id) return;
            if (details is null) DetailsFailed = Details is null;
            else (Details, DetailsFailed) = (details, false);
            if (details is not null) ContainerExits[id] = details.Exit;
        }
        finally { (readsDetails, containerDetailsRead) = (false, DateTime.UtcNow); }
        Changed?.Invoke();
    }

    /// In place of Do: what the app does itself raises no alert for 15 seconds, counted
    /// from when Docker is done, since a stop can take ten.
    public async void DoContainer(string action, Container container)
    {
        if (!Busy.Add(container.Id)) return;
        containerAlerts.Suppress(container.Id, DateTime.UtcNow);
        Changed?.Invoke();
        Notice = await docker.Do(action, container) is { } problem ? $"{container.Name}: {problem}" : null;
        containerAlerts.Suppress(container.Id, DateTime.UtcNow);
        Busy.Remove(container.Id);
        await Read();
        Changed?.Invoke();
    }

    /// The bell on a row: no more alerts for it until it has been healthy for 10 minutes.
    public void AcknowledgeContainer(string id)
    {
        containerAlerts.Acknowledge(id);
        Changed?.Invoke();
    }

    /// A click on a container toast: its containers were seen.
    public void AcknowledgeToast(Toast toast)
    {
        int at = toasted.FindIndex(item => ReferenceEquals(item.Toast, toast));
        if (at < 0) return;
        foreach (var id in toasted[at].Ids) containerAlerts.Acknowledge(id);
        toasted.RemoveAt(at);
        Changed?.Invoke();
    }

    public void OpenDockerApp()
    {
        if (DockerApp?.Open() is { } problem) { Notice = problem; Changed?.Invoke(); }
    }
}
