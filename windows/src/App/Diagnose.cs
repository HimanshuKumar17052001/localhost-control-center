using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Screen = System.Windows.Forms.Screen;

namespace Lcc.App;

/// `LocalhostControlCenter.exe --diagnose`: what the app would see, as text, and nothing
/// else: no window, no tray icon, also while the app runs. Each part says what went wrong
/// instead of failing. Run it as `LocalhostControlCenter.exe --diagnose | more`, or into a
/// file; started from a terminal without that, it writes into the terminal it came from.
static partial class Diagnose
{
    public static void Run(string folder)
    {
        var text = new StringBuilder();
        void Line(string line = "") => text.AppendLine(line);
        void Item(string name, object? value) => Line($"  {name}: {value}");
        void Part(string title, Action read)
        {
            Line();
            Line(title);
            try { read(); } catch (Exception error) { Item("could not be read", error.Message); }
        }

        Line("Localhost Control Center diagnostics");
        Line(new string('=', 36));
        Item("Version", Updates.Current);
        Item("Program", Environment.ProcessPath);
        Item("Windows", $"{Environment.OSVersion.Version} {RuntimeInformation.OSArchitecture}, the app {RuntimeInformation.ProcessArchitecture}");
        Item("Its files", folder);
        Part("Screens", () =>
        {
            foreach (var screen in Screen.AllScreens)
                Item(screen.DeviceName, $"{screen.Bounds.Width}x{screen.Bounds.Height} at {screen.Bounds.X},{screen.Bounds.Y}, work area {screen.WorkingArea.Width}x{screen.WorkingArea.Height}{(screen.Primary ? ", primary" : "")}, scale {Native.ScaleAt(new Native.Point { X = screen.Bounds.X + screen.Bounds.Width / 2, Y = screen.Bounds.Y + screen.Bounds.Height / 2 }):0.##}");
        });
        Part("Ports", () =>
        {
            var ports = PortTable.Scan();
            Item("listening", $"{ports.Count}, of them Windows' own {ports.Count(item => item.Owner == Owner.System)}");
            foreach (var item in ports.Where(item => item.Owner != Owner.System).Take(40)) Item($":{item.Port}", $"{item.Program} (pid {item.Pid}, {item.Owner}{(item.OnNetwork ? ", on the network" : "")})");
        });
        Part("Docker", () =>
        {
            using var docker = new Docker();
            var list = docker.List().GetAwaiter().GetResult();
            Item("engine", list is null ? "none answers (docker_engine, dockerDesktopLinuxEngine, podman-machine-default)" : $"answers, {list.Count} containers, {list.Count(item => item.IsRunning)} running");
        });
        Part("Shells and tools", () =>
        {
            Item("PowerShell", CommandRun.FindShell());
            Item("git", Worktrees.FindGit(Environment.GetEnvironmentVariable("PATH"), Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)) ?? "not found");
            Item("kubectl", KubeSwitch.FindKubectl(Environment.GetEnvironmentVariable("PATH")) ?? "not found");
            Item("the stand-ins", File.Exists(Path.Combine(folder, "guard", "guard.exe")) ? "in place" : "not yet: the run box puts them in place");
        });
        Part("kubectl and AWS", () =>
        {
            var paths = Lcc.Kube.Paths(UserVariables.Get("KUBECONFIG"), Folders.Home);
            Item("kubeconfig", string.Join("; ", paths.Select(path => $"{Folders.Short(path)}{(File.Exists(path) ? "" : " (missing)")}")));
            var config = Lcc.Kube.Load(paths);
            Item("current context", config?.CurrentContext is { } current ? $"{current.ShortName}, namespace {current.EffectiveNamespace}" : "none");
            Item("contexts", config?.Contexts.Count ?? 0);
            var aws = Lcc.Aws.Read(Folders.Home, UserVariables.Get);
            Item("AWS profile", aws is null ? "none" : $"{aws.Profile}, {aws.KindName}{(aws.Remaining(DateTime.UtcNow) is { } left ? $", {left}" : "")}");
        });
        Part("Settings", () =>
        {
            var settings = new Settings(folder);
            Item("place", settings.Value.Place);
            Item("bookmarks", settings.Value.Bookmarks.Count);
            Item("repositories", settings.Value.Repos.Count);
            Item("updates itself", settings.Value.UpdatesItself);
        });
        Line();
        Line("Remove anything private before you share it.");
        Write(text.ToString());
    }

    static void Write(string text)
    {
        // A program with a window has no console: into a pipe or a file as it is, else into
        // the terminal it was started from.
        if (!Console.IsOutputRedirected) AttachConsole(-1);
        using var output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false));
        output.Write(text);
    }

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AttachConsole(int pid);
}
