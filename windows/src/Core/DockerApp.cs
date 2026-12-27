using System.Diagnostics;

namespace Lcc;

/// The app behind a Docker engine, opened from a container row: Docker Desktop or Podman
/// Desktop. Plain Docker Engine has none.
public sealed record DockerApp(string Name, string Program)
{
    /// Which app runs the engine on that pipe, if it is installed. `docker_engine` is Docker
    /// Desktop's with Windows containers, and plain Docker Engine's too: then only when
    /// Docker Desktop is there.
    public static DockerApp? Behind(string? pipe, Func<string, bool> exists, IEnumerable<string> dockerDesktop, IEnumerable<string> podmanDesktop)
    {
        var (name, places) = pipe switch
        {
            "dockerDesktopLinuxEngine" or "docker_engine" => ("Docker Desktop", dockerDesktop),
            "podman-machine-default" => ("Podman Desktop", podmanDesktop),
            _ => ("", Enumerable.Empty<string>()),
        };
        return places.FirstOrDefault(exists) is { } program ? new DockerApp(name, program) : null;
    }

    /// Where each is installed for everyone, or for this user only.
    public static DockerApp? Find(string? pipe)
    {
        string programs = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var docker = new List<string>();
        if (InstallLocation("Docker Desktop") is { } installed) docker.Add(Path.Combine(installed, "Docker Desktop.exe"));
        docker.Add(Path.Combine(programs, "Docker", "Docker", "Docker Desktop.exe"));
        List<string> podman = [Path.Combine(local, "Programs", "podman-desktop", "Podman Desktop.exe"), Path.Combine(programs, "Podman Desktop", "Podman Desktop.exe")];
        return Behind(pipe, File.Exists, docker, podman);
    }

    /// Starting it again while it runs brings its window forward. Returns what went wrong.
    public string? Open()
    {
        try { Process.Start(new ProcessStartInfo(Program) { UseShellExecute = true })?.Dispose(); return null; }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException) { return $"Could not open {Name}: {error.Message}"; }
    }

    static string? InstallLocation(string name)
    {
        try
        {
            using var key = Microsoft.Win32.Registry.LocalMachine.OpenSubKey($@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{name}");
            return key?.GetValue("InstallLocation") as string is { Length: > 0 } folder ? folder : null;
        }
        catch (Exception error) when (error is System.Security.SecurityException or UnauthorizedAccessException or IOException or PlatformNotSupportedException) { return null; }
    }
}
