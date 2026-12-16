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
        // Another folder for its files, so a test does not touch the installed copy's.
        var folder = args is ["--data", var other, ..] ? System.IO.Path.GetFullPath(other) : System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LocalhostControlCenter");
        using var only = new System.Threading.Mutex(true, "LocalhostControlCenter " + folder.ToLowerInvariant().Replace('\\', '/'), out bool first);
        if (!first) return;
        // What went wrong, for a bug report; it stays on this PC.
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            try { System.IO.Directory.CreateDirectory(folder); System.IO.File.AppendAllText(System.IO.Path.Combine(folder, "errors.txt"), $"{DateTime.Now:u} {typeof(Program).Assembly.GetName().Version?.ToString(3)}\n{e.ExceptionObject}\n\n"); } catch { }
        };

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        using var model = new Model(app.Dispatcher, folder);
        var widget = new Widget(model);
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
        widget.Show();
        app.Run();
        tray.Visible = false;
    }

    static bool Holds(Forms.ToolStripDropDown menu, System.Drawing.Point at) =>
        menu.Visible && (menu.Bounds.Contains(at) || menu.Items.OfType<Forms.ToolStripMenuItem>().Any(item => item.HasDropDownItems && Holds(item.DropDown, at)));

    static void Fill(Forms.ContextMenuStrip menu, Widget widget, Model model, Application app)
    {
        menu.Items.Clear();
        menu.Items.Add("Open Panel", null, (_, _) => widget.SetOpen(true));
        menu.Items.Add("Run Command…", null, (_, _) => { widget.SetOpen(true); widget.Panel.RunView.Open(); });
        var position = new Forms.ToolStripMenuItem("Position");
        foreach (var (edge, title) in ((Edge, string)[])[(Edge.Home, "Top Center"), (Edge.Left, "Left Edge"), (Edge.Right, "Right Edge"), (Edge.Bottom, "Bottom Edge"), (Edge.Top, "Top Edge")])
            position.DropDownItems.Add(new Forms.ToolStripMenuItem(title, null, (_, _) => widget.MoveTo(edge)) { Checked = model.Settings.Value.Place.Edge == edge });
        position.DropDownItems.Add(new Forms.ToolStripMenuItem("Or drag it there, along any edge") { Enabled = false });
        menu.Items.Add(position);
        menu.Items.Add(new Forms.ToolStripMenuItem("Start with Windows", null, (_, _) => ToggleStart()) { Checked = StartsWithWindows });
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(new Forms.ToolStripMenuItem(model.Containers is null ? "Docker: not running" : "Docker: connected") { Enabled = false });
        menu.Items.Add("Releases on GitHub", null, (_, _) => Process.Start(new ProcessStartInfo("https://github.com/HimanshuKumar17052001/localhost-control-center/releases") { UseShellExecute = true }));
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
