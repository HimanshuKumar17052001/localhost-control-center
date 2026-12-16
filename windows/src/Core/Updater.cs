using System.Diagnostics;
using System.IO.Compression;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;

namespace Lcc;

/// A version on GitHub, with the checksum GitHub gives for its download.
public sealed record Release(Version Version, Uri Download, string Sha256);

/// Finds a newer version, downloads and checks it, and puts it in this program's place.
/// Windows lets a running program be renamed, so the old one lies beside the new one until
/// that has shown that it works.
public sealed class Updater(string program, Version current, string? feed = null) : IDisposable
{
    const string Repository = "HimanshuKumar17052001/localhost-control-center", Program = "LocalhostControlCenter.exe";
    public static Uri Releases => new($"https://github.com/{Repository}/releases");

    readonly HttpClient http = new() { Timeout = TimeSpan.FromMinutes(10), DefaultRequestHeaders = { { "User-Agent", $"LocalhostControlCenter-Windows/{current.ToString(3)}" } } };

    string New => program + ".new";
    string Old => program + ".old";
    string Zip => program + ".download";

    /// The newest version for this kind of PC, when it is newer than this one. `feed`, in
    /// test builds only, is a local folder in place of GitHub.
    public async Task<Release?> Find(string architecture)
    {
        var text = feed is not null ? await File.ReadAllTextAsync(Path.Combine(feed, "releases.json"))
            : await http.GetStringAsync($"https://api.github.com/repos/{Repository}/releases?per_page=100");
        return Newest(text, current, architecture);
    }

    public static string Architecture => RuntimeInformation.OSArchitecture == System.Runtime.InteropServices.Architecture.Arm64 ? "arm64" : "x64";

    /// The Mac app's versions are in the same list. The address is never read from it.
    public static Release? Newest(string releases, Version current, string architecture)
    {
        using var list = JsonDocument.Parse(releases);
        Release? newest = null;
        foreach (var item in list.RootElement.EnumerateArray())
        {
            if (item.GetProperty("draft").GetBoolean() || item.GetProperty("tag_name").GetString() is not { } tag || !tag.StartsWith("windows-v")) continue;
            if (!Version.TryParse(tag["windows-v".Length..], out var version) || version.Build < 0 || version.Revision >= 0 || version <= (newest?.Version ?? current)) continue;
            var name = $"LocalhostControlCenter-{version}-windows-{architecture}.zip";
            foreach (var asset in item.GetProperty("assets").EnumerateArray())
                if (asset.GetProperty("name").GetString() == name && asset.TryGetProperty("digest", out var digest) && digest.GetString() is { } sum && sum.StartsWith("sha256:") && sum.Length == 71)
                    newest = new Release(version, new Uri($"https://github.com/{Repository}/releases/download/{tag}/{name}"), sum[7..].ToLowerInvariant());
        }
        return newest;
    }

    /// Whether this account may change the folder the program is in.
    public bool CanReplace
    {
        get
        {
            try { using var probe = File.Create(program + ".probe", 1, FileOptions.DeleteOnClose); return true; }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
        }
    }

    /// Downloads the version, and lays its program beside this one once it is what it
    /// should be: the published checksum, this program, that version.
    public async Task Prepare(Release release)
    {
        try
        {
            await using (var source = feed is not null ? File.OpenRead(Path.Combine(feed, Path.GetFileName(release.Download.LocalPath))) : await http.GetStreamAsync(release.Download))
            await using (var file = File.Create(Zip)) await source.CopyToAsync(file);
            await Task.Run(() =>
            {
                using (var file = File.OpenRead(Zip))
                    if (Convert.ToHexStringLower(SHA256.HashData(file)) != release.Sha256) throw new InvalidDataException("The download does not match the published checksum.");
                using (var zip = ZipFile.OpenRead(Zip))
                    (zip.GetEntry(Program) ?? throw new InvalidDataException("The download holds another program.")).ExtractToFile(New, true);
                var info = FileVersionInfo.GetVersionInfo(New);
                if (info.ProductName != "Localhost Control Center" || new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart) != release.Version)
                    throw new InvalidDataException("The download is another program or version.");
            });
        }
        catch { Forget(New); throw; }
        finally { Forget(Zip); }
    }

    public void Swap()
    {
        File.Move(program, Old, true);
        try { File.Move(New, program); }
        catch { File.Move(Old, program); throw; }
    }

    /// The new version did not work: this one takes its place again.
    public void SwapBack()
    {
        // Windows may hold a program for a moment after it has ended.
        for (int i = 0; ; i++)
        {
            try { File.Move(program, New, true); break; }
            catch (Exception error) when (i < 20 && error is IOException or UnauthorizedAccessException) { Thread.Sleep(250); }
        }
        File.Move(Old, program);
        Forget(New);
    }

    /// What an earlier update left, once nothing uses it any more.
    public void CleanUp() { foreach (var file in (string[])[Old, New, Zip]) Forget(file); }

    static void Forget(string file) { try { File.Delete(file); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } }

    public void Dispose() => http.Dispose();
}
