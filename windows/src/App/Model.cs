using System.Diagnostics;
using System.Windows.Threading;

namespace Lcc.App;

/// What the widget shows. Ports and containers are read off the window's thread, more
/// often while the panel is open.
sealed class Model : IDisposable
{
    readonly Dispatcher dispatcher;
    readonly DispatcherTimer timer;
    readonly Docker docker = new();
    bool isOpen, readsPorts, readsContainers;

    public Settings Settings { get; }
    public RunBox RunBox { get; }
    public List<Listener>? Ports { get; private set; }
    /// Null while no Docker engine answers.
    public List<Container>? Containers { get; private set; }
    /// What the last action could not do.
    public string? Notice { get; set; }
    public HashSet<string> Busy { get; } = [];
    public event Action? Changed;

    public Model(Dispatcher dispatcher, string folder)
    {
        this.dispatcher = dispatcher;
        Settings = new Settings(folder);
        var guard = System.IO.Path.Combine(folder, "guard");
        RunBox = new RunBox(action => dispatcher.BeginInvoke(action), guard) { Prepare = () => GuardInstaller.Install(() => typeof(Model).Assembly.GetManifestResourceStream("guard.exe"), guard) };
        RunBox.Changed += () => Changed?.Invoke();
        timer = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, async (_, _) => await Read(), dispatcher);
        _ = Read();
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
        await Task.WhenAll(ReadPorts(), ReadContainers());
    }

    async Task ReadPorts()
    {
        if (readsPorts) return;
        readsPorts = true;
        try { Ports = await Task.Run(PortTable.Scan); }
        catch (Exception error) { Notice = $"Could not read the ports: {error.Message}"; }
        finally { readsPorts = false; }
        Changed?.Invoke();
    }

    async Task ReadContainers()
    {
        if (readsContainers) return;
        readsContainers = true;
        try { Containers = await Task.Run(() => docker.List()); }
        catch { Containers = null; }
        finally { readsContainers = false; }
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

    public async void Do(string action, Container container)
    {
        if (!Busy.Add(container.Id)) return;
        Changed?.Invoke();
        Notice = await docker.Do(action, container) is { } problem ? $"{container.Name}: {problem}" : null;
        Busy.Remove(container.Id);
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
    public void OpenTerminal(string folder)
    {
        try { Process.Start(new ProcessStartInfo("wt.exe", ["-d", folder]) { UseShellExecute = true }); }
        catch { try { Process.Start(new ProcessStartInfo(CommandRun.FindShell()) { WorkingDirectory = folder, UseShellExecute = true }); } catch (Exception error) { Notice = error.Message; } }
    }

    public void Dispose()
    {
        timer.Stop();
        RunBox.StopAll();
        docker.Dispose();
    }
}
