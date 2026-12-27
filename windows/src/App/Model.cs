using System.Windows.Threading;

namespace Lcc.App;

/// What the widget shows. Ports and containers are read off the window's thread, more
/// often while the panel is open.
sealed partial class Model : IDisposable
{
    readonly Dispatcher dispatcher;
    readonly DispatcherTimer timer;
    readonly Docker docker = new();
    bool isOpen, readsPorts, readsContainers, readsContext, readsAgents, readsRepos;
    DateTime reposRead, detailsRead;
    /// Repositories whose git took too long, until when they are left alone.
    readonly System.Collections.Concurrent.ConcurrentDictionary<string, DateTime> slow = new(StringComparer.OrdinalIgnoreCase);
    string lastFolder = "";
    readonly string dataFolder;

    public Settings Settings { get; }
    public RunBox RunBox { get; }
    public List<Listener>? Ports { get; private set; }
    /// Null while no Docker engine answers.
    public List<Container>? Containers { get; private set; }
    /// The current kubectl context, and the AWS profile with how long it lasts: read from
    /// their files, never from a cluster or AWS.
    public KubeContext? Cluster { get; private set; }
    public AwsStatus? Cloud { get; private set; }
    /// Coding agents that run now.
    public List<AgentProcess> AgentList { get; private set; } = [];
    /// Repositories commands ran in, with their worktrees: only those that have more than one.
    public List<Repo> Repos { get; private set; } = [];
    /// What the last action could not do.
    public string? Notice { get; set; }
    public HashSet<string> Busy { get; } = [];
    public event Action? Changed;
    /// Something to say in a toast; shown only while the panel is closed.
    public event Action<Toast>? Toasted;

    public void Say(Toast toast)
    {
        if (!dispatcher.CheckAccess()) { dispatcher.BeginInvoke(() => Say(toast)); return; }
        Toasted?.Invoke(toast);
    }

    public Model(Dispatcher dispatcher, string folder)
    {
        this.dispatcher = dispatcher;
        dataFolder = folder;
        Settings = new Settings(folder);
        DecideWelcome();
        StartPortsAndDisk(folder);
        var guard = System.IO.Path.Combine(folder, "guard");
        RunBox = new RunBox(action => dispatcher.BeginInvoke(action), guard) { Prepare = () => GuardInstaller.Install(() => typeof(Model).Assembly.GetManifestResourceStream("guard.exe"), guard) };
        RunBox.Changed += () =>
        {
            Changed?.Invoke();
            if (RunBox.Folder != lastFolder) { lastFolder = RunBox.Folder; NoteRepo(lastFolder); }
        };
        // It may have made a worktree, or changed files.
        RunBox.Finished += run => NoteRepo(run.Folder);
        RunBox.ClusterRefused += ClusterFound;
        StartCommands(folder);
        timer = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, async (_, _) => await Read(), dispatcher);
        // Once the window's thread runs: before, what a read finds would come back on another
        // thread, where the panel can't be drawn and a toast is lost.
        dispatcher.BeginInvoke(() => _ = Read());
    }

    public bool IsOpen
    {
        get => isOpen;
        set { isOpen = value; timer.Interval = TimeSpan.FromSeconds(value ? 3 : 10); if (value) _ = Read(); }
    }

    /// Each on its own: a Docker that does not answer must not hold up the ports.
    public async Task Read()
    {
        timer.Interval = TimeSpan.FromSeconds(isOpen ? 3 : 10);
        await Task.WhenAll(ReadPorts(), ReadContainersAndAlerts(), ReadContext(), ReadAgents(), ReadRepos(false), ReadDisk());
        TickAws();
    }

    async Task ReadContext()
    {
        if (readsContext) return;
        readsContext = true;
        try
        {
            // As the newest PowerShell has them, when the hook said so; else the user's own.
            var (kubeconfig, profile) = (ShellEnv?.Kubeconfig ?? UserVariables.Get("KUBECONFIG"), ShellEnv?.AwsProfile);
            var (cluster, cloud) = await Task.Run(() => (Lcc.Kube.Current(Lcc.Kube.Paths(kubeconfig, Folders.Home)), Lcc.Aws.Read(Folders.Home, name => name == "AWS_PROFILE" && profile is not null ? profile : UserVariables.Get(name))));
            // Drawn again only when something is new: a list being drawn again can't be read
            // by a screen reader at that moment.
            if (cluster == Cluster && cloud == Cloud) return;
            (Cluster, Cloud) = (cluster, cloud);
        }
        // Only something more to show: the rest of the panel must not fail for it.
        catch (Exception) { return; }
        finally { readsContext = false; }
        Changed?.Invoke();
    }

    async Task ReadAgents()
    {
        if (readsAgents) return;
        readsAgents = true;
        try
        {
            var list = await Task.Run(Lcc.Agents.Scan);
            if (list.SequenceEqual(AgentList)) return;
            AgentList = list;
        }
        catch (Exception) { return; }
        finally { readsAgents = false; }
        Changed?.Invoke();
    }

    /// Git is asked now and then. Which worktrees there are is read once a minute; what
    /// changed in them, which takes git longer, only while the panel is open, as on the Mac.
    async Task ReadRepos(bool now)
    {
        bool details = isOpen;
        if (readsRepos || (!now && DateTime.UtcNow - (details ? detailsRead : reposRead) < TimeSpan.FromSeconds(details ? 15 : 60))) return;
        readsRepos = true;
        var known = Settings.Value.Repos.ToList();
        var before = Repos;
        try
        {
            var repos = await Task.Run(() => known.Select(common =>
            {
                Repo? Last() => before.FirstOrDefault(repo => repo.CommonFolder.Equals(common, StringComparison.OrdinalIgnoreCase));
                if (slow.TryGetValue(common, out var until) && until > DateTime.UtcNow) return Last();
                var repo = Worktrees.Read(common, details);
                if (repo is { Slow: true }) slow[common] = DateTime.UtcNow.AddMinutes(10);
                if (repo is { Slow: true, Worktrees.Count: 0 }) return Last();
                // With the panel closed, what was known of each worktree stays until it opens.
                return details || repo is null ? repo : repo with { Worktrees = repo.Worktrees.Select(item => Last()?.Worktrees.FirstOrDefault(old => old.Path == item.Path && old.Head == item.Head) is { } old ? item with { Changed = old.Changed, MergedInto = old.MergedInto } : item).ToList() };
            }).OfType<Repo>().Where(repo => repo.HasLinked).ToList());
            // A lock without a reason is "", which a record writes as it writes null.
            static string Key(List<Repo> list) => string.Join('\n', list.SelectMany(repo => repo.Worktrees.Select(item => $"{repo.CommonFolder}|{item}|{item.LockReason is not null}")));
            if (Key(repos) == Key(Repos)) return;
            Repos = repos;
        }
        // Only something more to show: the rest of the panel must not fail for it.
        catch (Exception) { return; }
        finally
        {
            (readsRepos, reposRead) = (false, DateTime.UtcNow);
            if (details) detailsRead = reposRead;
        }
        Changed?.Invoke();
    }

    /// Remembers the repository a command ran in, and reads its worktrees again.
    async void NoteRepo(string folder)
    {
        try
        {
            if (await Task.Run(() => Worktrees.CommonFolder(folder)) is not { } common) return;
            var list = Settings.Value.Repos;
            if (!(list.Count > 0 && list[0].Equals(common, StringComparison.OrdinalIgnoreCase)))
            {
                list.RemoveAll(item => item.Equals(common, StringComparison.OrdinalIgnoreCase));
                list.Insert(0, common);
                if (list.Count > 12) list.RemoveRange(12, list.Count - 12);
                Settings.Save();
            }
            if (DateTime.UtcNow - reposRead > TimeSpan.FromSeconds(3)) await ReadRepos(true);
        }
        // Only something more to show.
        catch (Exception) { }
    }

    public bool IsProduction(string context) => Settings.Value.Production.Contains(context);

    public void ToggleProduction(string context)
    {
        if (!Settings.Value.Production.Remove(context)) Settings.Value.Production.Add(context);
        Settings.Save();
        Changed?.Invoke();
    }

    async Task ReadPorts()
    {
        if (readsPorts) return;
        readsPorts = true;
        try { Ports = await Task.Run(PortTable.Scan); NotePorts(Ports); }
        catch (Exception error) { Notice = $"Could not read the ports: {error.Message}"; }
        finally { readsPorts = false; }
        Changed?.Invoke();
    }

    public async void Stop(Listener listener)
    {
        try { Notice = await Task.Run(() => PortTable.Stop(listener)); }
        catch (Exception error) { Notice = $"Could not stop {listener.Program}: {error.Message}"; }
        await Task.Delay(200);
        await Read();
        Changed?.Invoke();
    }

    public void ToggleBookmark(string command, string folder)
    {
        if (Settings.Value.Bookmarks.RemoveAll(item => item.Command == command && item.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase)) == 0)
            Settings.Value.Bookmarks.Insert(0, new Bookmark(command, folder));
        Settings.Save();
        Changed?.Invoke();
    }

    /// A terminal window in the folder, with nothing run in it.
    public void OpenTerminal(string folder) => RunInTerminal(null, folder);

    /// A new terminal window that runs the command in its folder, and stays open.
    public void RunInTerminal(string? command, string folder)
    {
        // Checked there as in the run box, with the same stand-ins.
        if (Terminal.Open(command, folder, System.IO.Path.Combine(dataFolder, "guard"), RunBox.Prepare) is { } problem) { Notice = problem; Changed?.Invoke(); }
    }

    public void Dispose()
    {
        timer.Stop();
        StopCommands();
        RunBox.StopAll();
        docker.Dispose();
    }
}
