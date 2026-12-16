using System.Diagnostics;
using System.Windows.Threading;

namespace Lcc.App;

/// Keeps the app up to date without anybody's help: looks a minute after the start and every
/// six hours, gets the new version ready, and changes to it in a moment when nobody would
/// notice. The menu turns it off.
sealed class Updates : IDisposable
{
#if UPDATE_TEST
    static readonly TimeSpan First = TimeSpan.FromSeconds(2), Every = TimeSpan.FromSeconds(10), Steady = TimeSpan.FromSeconds(2);
    static readonly string? Feed = Environment.GetEnvironmentVariable("LCC_UPDATE_FEED");
    public static readonly TimeSpan Quiet = TimeSpan.FromSeconds(1);
#else
    static readonly TimeSpan First = TimeSpan.FromMinutes(1), Every = TimeSpan.FromHours(6), Steady = TimeSpan.FromSeconds(5);
    static readonly string? Feed = null;
    /// How long nobody has used the panel before the app may start again.
    public static readonly TimeSpan Quiet = TimeSpan.FromMinutes(1);
#endif
    static readonly TimeSpan Patience = TimeSpan.FromSeconds(30);

    public static Version Current { get; } = new(typeof(Updates).Assembly.GetName().Version!.ToString(3));

    readonly Model model;
    readonly Updater updater = new(Environment.ProcessPath!, Current, Feed);
    readonly DispatcherTimer look, wait;
    Release? ready;
    bool busy, asked;

    /// Nobody uses the app, and nothing would be lost by starting it again. Asked for, it
    /// need only be closed, with nothing running.
    public Func<bool, bool> IsQuiet { get; set; } = _ => false;
    /// Steps aside for the new version, and comes back if that does not work.
    public Action Leave { get; set; } = () => { };
    public Action Return { get; set; } = () => { };
    public Action Quit { get; set; } = () => { };
    public IEnumerable<string> Arguments { get; set; } = [];

    /// A version that is out but was not installed: turned off, not possible here, or it did
    /// not start.
    public Release? Offered { get; private set; }

    public Updates(Model model)
    {
        this.model = model;
        look = new DispatcherTimer(First, DispatcherPriority.Background, async (_, _) => { look!.Interval = Every; await Look(); }, Dispatcher.CurrentDispatcher);
        wait = new DispatcherTimer(TimeSpan.FromSeconds(2), DispatcherPriority.Background, async (_, _) => { if (IsQuiet(asked)) await Change(); }, Dispatcher.CurrentDispatcher) { IsEnabled = false };
    }

    public bool ItsOwnWay
    {
        get => model.Settings.Value.UpdatesItself;
        set
        {
            model.Settings.Value.UpdatesItself = value;
            model.Settings.Save();
            if (!value) { wait.Stop(); Offered ??= ready; }
            else if (ready is not null) { Offered = null; wait.Start(); }
            else (look.Interval, look.IsEnabled) = (TimeSpan.FromSeconds(1), true);
        }
    }

    /// Asked for in the menu: gets the version and changes to it at the next quiet moment,
    /// which is when the menu and the panel are closed.
    public async Task Install()
    {
        if (Offered is not { } release) return;
        asked = true;
        if (ready is not null) { Offered = null; wait.Start(); return; }
        if (!updater.CanReplace) { Process.Start(new ProcessStartInfo(Updater.Releases.ToString()) { UseShellExecute = true }); return; }
        await Get(release);
    }

    async Task Look()
    {
        if (busy || ready is not null) return;
        try
        {
            if (await updater.Find(Updater.Architecture) is not { } release) return;
            if (ItsOwnWay && model.Settings.Value.SkippedVersion != release.Version.ToString() && updater.CanReplace && !Native.IsMetered()) await Get(release);
            else Offered = release;
        }
        // No network, or GitHub is busy: the next look may do better.
        catch (Exception error) when (error is System.Net.Http.HttpRequestException or TaskCanceledException or System.IO.IOException or System.Text.Json.JsonException) { }
    }

    async Task Get(Release release)
    {
        if (busy) return;
        busy = true;
        try
        {
            await updater.Prepare(release);
            (ready, Offered) = (release, null);
            wait.Start();
        }
        catch (System.IO.InvalidDataException) { Skip(release); }
        catch (Exception error) when (error is System.Net.Http.HttpRequestException or TaskCanceledException or System.IO.IOException or UnauthorizedAccessException) { }
        finally { busy = false; }
    }

    void Skip(Release release)
    {
        Offered = release;
        model.Settings.Value.SkippedVersion = release.Version.ToString();
        model.Settings.Save();
    }

    /// The new version starts while this one waits, out of sight, until that says it works.
    async Task Change()
    {
        wait.Stop();
        if (ready is not { } release || busy) return;
        (busy, ready) = (true, null);
        var name = $"LocalhostControlCenter-{Guid.NewGuid():N}";
        using var works = new System.Threading.EventWaitHandle(false, System.Threading.EventResetMode.ManualReset, name);
        try { updater.Swap(); }
        catch (Exception error) when (error is System.IO.IOException or UnauthorizedAccessException) { busy = false; Skip(release); return; }
        Leave();
        Process? next = null;
        bool started = false;
        try
        {
            next = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, [.. Arguments, "--works", name]));
            started = await Task.Run(() =>
            {
                var until = DateTime.UtcNow + Patience;
                while (DateTime.UtcNow < until && next is { HasExited: false }) if (works.WaitOne(200)) return true;
                return works.WaitOne(0);
            });
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException) { }
        if (started) { Quit(); return; }
        try { if (next is { HasExited: false }) { next.Kill(); next.WaitForExit(5000); } } catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception) { }
        await Task.Run(updater.SwapBack);
        busy = false;
        Skip(release);
        Return();
    }

    /// In the new version: says that it works, after a few seconds of doing so.
    public void Confirm(string name)
    {
        var timer = new DispatcherTimer { Interval = Steady };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            if (System.Threading.EventWaitHandle.TryOpenExisting(name, out var works)) using (works) works.Set();
            // The old version ends now; its file can go a little later.
            var later = new DispatcherTimer { Interval = TimeSpan.FromSeconds(10) };
            later.Tick += (_, _) => { later.Stop(); updater.CleanUp(); };
            later.Start();
        };
        timer.Start();
    }

    public void CleanUp() => updater.CleanUp();
    public void Dispose() { look.Stop(); wait.Stop(); updater.Dispose(); }
}
