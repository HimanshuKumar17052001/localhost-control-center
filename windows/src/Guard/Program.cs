using System.Diagnostics;
using Lcc;

// The app installs this program once per tool, under the tool's name and in a folder of
// its own (guard\kubectl\kubectl.exe), and puts those folders first on the PATH of the
// shells it starts. It runs the real tool with the same arguments, unless they may change
// a cluster. As guard.exe it only answers: exit code 3 when the words after --check do.
var self = Environment.ProcessPath!;
var tool = Path.GetFileNameWithoutExtension(self).ToLowerInvariant();
if (tool == "guard") return args is ["--check", ..] && ClusterRule.Changes(args[1..]) ? 3 : 0;

if (ClusterRule.Changes([tool, .. args]))
{
    Console.Error.WriteLine(ClusterRule.Message);
    return 1;
}

var root = Path.GetDirectoryName(Path.GetDirectoryName(self))!;
var folders = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries)
    .Where(folder => !folder.Trim('"').StartsWith(root, StringComparison.OrdinalIgnoreCase)).ToArray();
// The copy that was asked for by its full path, if it is one of this tool, else the first
// one there is.
var asked = Environment.GetEnvironmentVariable("LCC_GUARD_REAL") is { Length: > 0 } path && ClusterRule.Name(path) == tool && File.Exists(path) ? path : null;
var real = asked ?? folders.SelectMany(folder => new[] { ".exe", ".cmd", ".bat" }.Select(extension => Path.Combine(folder.Trim('"'), tool + extension))).FirstOrDefault(File.Exists);
if (real is null)
{
    Console.Error.WriteLine($"{tool}: command not found");
    return 127;
}
var start = new ProcessStartInfo(real) { UseShellExecute = false };
foreach (var argument in args) start.ArgumentList.Add(argument);
start.Environment["PATH"] = string.Join(';', folders);
start.Environment.Remove("LCC_GUARD_REAL");
using var process = Process.Start(start)!;
// Ctrl-C goes to the tool as well, which decides.
Console.CancelKeyPress += (_, e) => e.Cancel = true;
process.WaitForExit();
return process.ExitCode;
