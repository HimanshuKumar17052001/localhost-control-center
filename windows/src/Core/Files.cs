namespace Lcc;

/// Small files the app reads, through links: a kubeconfig is often a link into a folder of
/// dotfiles, and a link's own size and time say nothing about what it points to.
public static class Files
{
    /// The file at the end of the links, or the path's own when it is none.
    public static FileInfo Real(string path)
    {
        var file = new FileInfo(path);
        try
        {
            if (file.LinkTarget is not null && file.ResolveLinkTarget(true) is FileInfo target) return target;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        return file;
    }

    /// Its text, when it is there and at most `max` bytes.
    public static string? Small(string path, long max)
    {
        try
        {
            var file = Real(path);
            return file.Exists && file.Length <= max ? File.ReadAllText(file.FullName) : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }
}
