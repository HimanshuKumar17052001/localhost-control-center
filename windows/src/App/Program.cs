using System.Diagnostics;
using System.Windows;
using Forms = System.Windows.Forms;

namespace Lcc.App;

static class Program
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", Name = "Localhost Control Center";

    [STAThread]
    static void Main(string[] args)
    {
#if BROKEN
        Environment.Exit(1);
#elif HANGS
        System.Threading.Thread.Sleep(System.Threading.Timeout.Infinite);
#endif
        // Another folder for its files, so a test does not touch the installed copy's.
        var folder = args is ["--data", var other, ..] ? System.IO.Path.GetFullPath(other) : System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LocalhostControlCenter");
        // A report, and nothing else: also while the app runs.
        if (Array.IndexOf(args, "--diagnose") >= 0) { Diagnose.Run(folder); return; }
        var lockName = "LocalhostControlCenter " + folder.ToLowerInvariant().Replace('\\', '/');
        var only = new System.Threading.Mutex(true, lockName, out bool first);
        if (!first) return;
        // What went wrong, for a bug report; it stays on this PC.
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            try { System.IO.Directory.CreateDirectory(folder); System.IO.File.AppendAllText(System.IO.Path.Combine(folder, "errors.txt"), $"{DateTime.Now:u} {typeof(Program).Assembly.GetName().Version?.ToString(3)}\n{e.ExceptionObject}\n\n"); } catch { }
        };

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        using var model = new Model(app.Dispatcher, folder) { StartsWithWindows = () => StartsWithWindows, ToggleStartWithWindows = ToggleStart };
        var widget = new Widget(model);
        // The welcome's first step: the same card as the menu's.
        (model.HasShellHook, model.SetUpShellHook) = (() => model.HookIsSetUp, () => { widget.SetOpen(true); widget.Panel.ShowHookSetup(); });
        using var tray = new Forms.NotifyIcon { Text = Name, Visible = true };
        using (var icon = Application.GetResourceStream(new Uri("pack://application:,,,/app.ico")).Stream) tray.Icon = new System.Drawing.Icon(icon, Forms.SystemInformation.SmallIconSize);
        var menu = tray.ContextMenuStrip = new Forms.ContextMenuStrip();
        // Shown from the panel, the menu does not notice a click in another program.
        widget.HasMenu = clicked =>
        {
            if (menu.Visible && clicked && !Holds(menu, Forms.Cursor.Position)) menu.Close();
            return menu.Visible;
        };
        tray.ContextMenuStrip.Opening += (_, e) => { Fill(tray.ContextMenuStrip, widget, model, app); e.Cancel = false; };
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) widget.SetOpen(!widget.IsOpen); };
        widget.ShowMenu = () => { Fill(tray.ContextMenuStrip, widget, model, app); tray.ContextMenuStrip.Show(Forms.Cursor.Position); Native.Buttons(); };
        app.SessionEnding += (_, _) => model.RunBox.StopAll();
        using var updates = Program.updates = new Updates(model)
        {
            Arguments = args is ["--data", ..] ? args[..2] : [],
            IsQuiet = asked => !menu.Visible && widget.IsQuiet(Updates.Quiet, asked),
            // One copy at a time: the next one needs the lock and the place on the screen.
            Leave = () => { tray.Visible = false; widget.StepAside(true); only.ReleaseMutex(); only.Dispose(); },
            Return = () => { only = new System.Threading.Mutex(true, lockName); widget.StepAside(false); model.ResumeCommands(); tray.Visible = true; },
            Quit = app.Shutdown,
        };
        widget.Show();
        // A new install opens the panel once, at its welcome.
        if (model.ShowsWelcome && model.Settings.IsNew) app.Dispatcher.BeginInvoke(() => widget.SetOpen(true, byHand: false), System.Windows.Threading.DispatcherPriority.Loaded);
        if (Array.IndexOf(args, "--works") is >= 0 and var at && at + 1 < args.Length) updates.Confirm(args[at + 1]);
        else updates.CleanUp();
        app.Run();
        only.Dispose();
        tray.Visible = false;
    }

    static Updates updates = null!;

    static bool Holds(Forms.ToolStripDropDown menu, System.Drawing.Point at) =>
        menu.Visible && (menu.Bounds.Contains(at) || menu.Items.OfType<Forms.ToolStripMenuItem>().Any(item => item.HasDropDownItems && Holds(item.DropDown, at)));

    static void Fill(Forms.ContextMenuStrip menu, Widget widget, Model model, Application app)
    {
        menu.Items.Clear();
        menu.Items.Add(new Forms.ToolStripMenuItem("Open Panel", null, (_, _) => widget.SetOpen(true)) { ShortcutKeyDisplayString = model.Settings.Value.PanelKey ? "Ctrl+Alt+Shift+L" : null });
        menu.Items.Add("Run Command…", null, (_, _) => { widget.SetOpen(true); widget.Panel.RunView.Open(); });
        menu.Items.Add("New Worktree…", null, (_, _) => { widget.SetOpen(true); model.StartWorktreeHere(); });
        menu.Items.Add(model.HookIsSetUp ? "Remove PowerShell Hook…" : "Set Up PowerShell Hook…", null, (_, _) => { widget.SetOpen(true); widget.Panel.ShowHookSetup(); });
        var position = new Forms.ToolStripMenuItem("Position");
        foreach (var (edge, title) in ((Edge, string)[])[(Edge.Home, "Top Center"), (Edge.Left, "Left Edge"), (Edge.Right, "Right Edge"), (Edge.Bottom, "Bottom Edge"), (Edge.Top, "Top Edge")])
            position.DropDownItems.Add(new Forms.ToolStripMenuItem(title, null, (_, _) => widget.MoveTo(edge)) { Checked = model.Settings.Value.Place.Edge == edge });
        position.DropDownItems.Add(new Forms.ToolStripMenuItem("Or drag it there, along any edge") { Enabled = false });
        menu.Items.Add(position);
        menu.Items.Add(new Forms.ToolStripMenuItem("Start with Windows", null, (_, _) => ToggleStart()) { Checked = StartsWithWindows });
        menu.Items.Add(new Forms.ToolStripMenuItem("Shortcut Ctrl+Alt+Shift+L", null, (_, _) =>
        {
            model.Settings.Value.PanelKey = !model.Settings.Value.PanelKey;
            model.Settings.Save();
            if (!widget.UsePanelKey(model.Settings.Value.PanelKey)) model.Notice = "Another program uses Ctrl+Alt+Shift+L.";
        }) { Checked = model.Settings.Value.PanelKey });
        menu.Items.Add(new Forms.ToolStripMenuItem("Warn When Disk Is Almost Full", null, (_, _) => model.WarnsDisk = !model.WarnsDisk) { Checked = model.WarnsDisk });
        menu.Items.Add(new Forms.ToolStripMenuItem("Update Automatically", null, (_, _) => updates.ItsOwnWay = !updates.ItsOwnWay) { Checked = updates.ItsOwnWay });
        if (updates.Offered is { } offered) menu.Items.Add($"Update to {offered.Version}", null, async (_, _) => await updates.Install());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(new Forms.ToolStripMenuItem($"Version {Updates.Current}") { Enabled = false });
        menu.Items.Add(new Forms.ToolStripMenuItem(model.Containers is null ? "Docker: not running" : "Docker: connected") { Enabled = false });
        menu.Items.Add("Releases on GitHub", null, (_, _) => Process.Start(new ProcessStartInfo(Updater.Releases.ToString()) { UseShellExecute = true }));
        menu.Items.Add("Quit Localhost Control Center", null, (_, _) => app.Shutdown());
    }

    static bool StartsWithWindows
    {
        // Only for the program where it is now: it may have been moved since.
        get { using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(RunKey); return key?.GetValue(Name) as string == $"\"{Environment.ProcessPath}\""; }
    }

    static void ToggleStart()
    {
        using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(RunKey);
        if (StartsWithWindows) key.DeleteValue(Name); else key.SetValue(Name, $"\"{Environment.ProcessPath}\"");
    }
}
