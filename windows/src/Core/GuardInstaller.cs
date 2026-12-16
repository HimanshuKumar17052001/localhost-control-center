namespace Lcc;

/// Puts the stand-ins for kubectl and the like in place: guard.exe, and one copy per tool
/// in a folder of its own.
public static class GuardInstaller
{
    public static void Install(Func<Stream?> program, string folder)
    {
        using var source = program() ?? throw new FileNotFoundException("guard.exe is missing from the app.");
        using var memory = new MemoryStream();
        source.CopyTo(memory);
        var bytes = memory.ToArray();
        Write(Path.Combine(folder, "guard.exe"));
        foreach (var tool in ClusterRule.Tools) Write(Path.Combine(folder, tool, tool + ".exe"));

        void Write(string path)
        {
            // An unchanged one stays: it may be running right now.
            if (File.Exists(path) && new FileInfo(path).Length == bytes.Length && File.ReadAllBytes(path).AsSpan().SequenceEqual(bytes)) return;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path, bytes);
        }
    }
}
