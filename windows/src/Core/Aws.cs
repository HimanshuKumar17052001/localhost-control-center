using System.Globalization;
using System.Text;
using System.Text.Json;

namespace Lcc;

public enum AwsKind { Sso, Role, SessionKeys, Keys, Process, Unknown }

/// How a profile gets its credentials and when they run out. Only names, regions, account
/// numbers and times: never a key or a token.
public sealed record AwsStatus(string Profile, AwsKind Kind, DateTime? Expires = null, string? Account = null, string? Region = null, string? Role = null)
{
    /// SSO sessions, assumed roles and session keys run out; long-lived keys do not.
    public bool IsTemporary => Kind is AwsKind.Sso or AwsKind.Role or AwsKind.SessionKeys;

    public TimeSpan? Left(DateTime now) => Expires is { } at ? at - now : null;

    /// "42m left", "1h 5m left", "expired".
    public string? Remaining(DateTime now)
    {
        if (Left(now) is not { } left) return null;
        if (left <= TimeSpan.Zero) return "expired";
        int minutes = (int)Math.Ceiling(left.TotalMinutes);
        return minutes < 60 ? $"{minutes}m left" : minutes % 60 == 0 ? $"{minutes / 60}h left" : $"{minutes / 60}h {minutes % 60}m left";
    }

    public string KindName => Kind switch { AwsKind.Sso => "SSO", AwsKind.Role => "role", AwsKind.SessionKeys => "session keys", AwsKind.Keys => "keys", AwsKind.Process => "credential process", _ => "profile" };

    /// "role Ops · account 1234 5678 9012 · eu-west-1", the parts that are known.
    public string Detail => string.Join(" · ", new[] { Role is null ? KindName : $"{KindName} {Role}", Account is null ? null : $"account {Aws.Grouped(Account)}", Region }.Where(part => part is not null));

    /// What renews these credentials, to be copied: the app never runs it. A profile name
    /// with more than letters, digits, dashes and dots is quoted for PowerShell.
    public string? LoginCommand => Kind == AwsKind.Sso ? Profile == "default" ? "aws sso login" : $"aws sso login --profile {Quoted(Profile)}" : null;

    static string Quoted(string text) => text.Length > 0 && text.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_' or '.') ? text : $"'{text.Replace("'", "''")}'";
}

/// Reads the AWS CLI's own files, as the Mac app does (AWSSession.swift): the config, the
/// credentials and the caches of SSO and assumed roles. Nothing goes over the network. Only
/// names, regions, account numbers and times are taken from them: keys and tokens are read
/// past, never kept, and a file is read again only when it changed.
public static class Aws
{
    public sealed record Profile(string Name, string? SsoStartUrl = null, string? SsoSession = null, string? RoleArn = null, bool UsesProcess = false, string? SsoAccount = null, string? Region = null);
    public sealed record Credentials(bool HasSessionToken, DateTime? Expires = null, string? Account = null, string? Region = null);
    public sealed record SsoToken(string StartUrl, DateTime Expires);
    public sealed record CachedRole(string? Arn, DateTime Expires);

    /// The active profile's status. Null when that profile is set up nowhere.
    public static AwsStatus? Read(string home, Func<string, string?> variable)
    {
        var profile = variable("AWS_PROFILE") ?? variable("AWS_DEFAULT_PROFILE") ?? "default";
        var folder = Path.Combine(home, ".aws");
        var config = Cached(variable("AWS_CONFIG_FILE") ?? Path.Combine(folder, "config"), 1024 * 1024, bytes => ParseConfig(Text(bytes))) ?? new();
        var credentials = Cached(variable("AWS_SHARED_CREDENTIALS_FILE") ?? Path.Combine(folder, "credentials"), 1024 * 1024, bytes => ParseCredentials(Text(bytes))) ?? new();
        var tokens = Cache<SsoToken>(Path.Combine(folder, "sso", "cache"), ParseSsoToken);
        var roles = Cache<CachedRole>(Path.Combine(folder, "cli", "cache"), ParseCachedRole);
        return Status(profile, config, credentials, tokens, roles);
    }

    /// What each file gave, by its path, with the time and size it had then.
    static readonly Dictionary<string, (DateTime Written, long Size, object? Value)> Seen = [];

    /// A file's parsed contents: parsed again only when the file changed. Its bytes are
    /// wiped once parsed.
    static T? Cached<T>(string path, long max, Func<byte[], T?> parse) where T : class
    {
        try
        {
            var file = Files.Real(path);
            if (!file.Exists || file.Length > max) return null;
            lock (Seen)
                if (Seen.TryGetValue(path, out var seen) && seen.Written == file.LastWriteTimeUtc && seen.Size == file.Length) return seen.Value as T;
            var bytes = File.ReadAllBytes(file.FullName);
            T? value;
            try { value = parse(bytes); }
            finally { Array.Clear(bytes); }
            lock (Seen) Seen[path] = (file.LastWriteTimeUtc, file.Length, value);
            return value;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    /// The newest JSON files of a cache folder, each parsed once.
    static List<T> Cache<T>(string folder, Func<byte[], T?> parse) where T : class
    {
        List<string> paths;
        try
        {
            var directory = new DirectoryInfo(folder);
            paths = directory.Exists ? directory.EnumerateFiles("*.json").OrderByDescending(file => file.LastWriteTimeUtc).Take(50).Select(file => file.FullName).ToList() : [];
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return []; }
        // Files that went are forgotten.
        lock (Seen)
            foreach (var gone in Seen.Keys.Where(key => key.StartsWith(folder + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) && !paths.Contains(key)).ToList()) Seen.Remove(gone);
        return paths.Select(path => Cached(path, 256 * 1024, parse)).OfType<T>().ToList();
    }

    static string Text(byte[] bytes) => new UTF8Encoding(false).GetString(bytes).TrimStart('\uFEFF');

    public static AwsStatus? Status(string profile, Dictionary<string, Profile> config, Dictionary<string, Credentials> credentials, List<SsoToken> tokens, List<CachedRole> roles)
    {
        var entry = credentials.GetValueOrDefault(profile);
        var settings = config.GetValueOrDefault(profile);
        if (entry is null && settings is null) return null;
        var region = settings?.Region ?? entry?.Region ?? config.GetValueOrDefault("default")?.Region;
        if (settings?.SsoStartUrl is { } url)
        {
            // Never signed in: it counts as run out.
            var token = tokens.Where(item => Same(item.StartUrl, url)).MaxBy(item => item.Expires);
            return new AwsStatus(profile, AwsKind.Sso, token?.Expires ?? DateTime.MinValue, settings.SsoAccount, region);
        }
        if (settings?.RoleArn is { } arn)
            return new AwsStatus(profile, AwsKind.Role, MatchingRole(arn, roles)?.Expires, AccountFromArn(arn), region, arn.Split('/')[^1]);
        if (entry is not null) return new AwsStatus(profile, entry.HasSessionToken ? AwsKind.SessionKeys : AwsKind.Keys, entry.HasSessionToken ? entry.Expires : null, entry.Account, region);
        return new AwsStatus(profile, settings!.UsesProcess ? AwsKind.Process : AwsKind.Unknown, null, null, region);
    }

    /// The newest cached credentials of arn:aws:iam::<account>:role/<path>/<name>.
    static CachedRole? MatchingRole(string arn, List<CachedRole> cached)
    {
        var parts = arn.Split(':');
        if (parts.Length < 6) return null;
        var (account, role) = (parts[4], parts[5].Split('/')[^1]);
        return cached.Where(item => item.Arn?.Contains($":{account}:assumed-role/{role}/", StringComparison.Ordinal) == true).MaxBy(item => item.Expires);
    }

    static bool Same(string one, string other) => one.Trim().TrimEnd('/', '#').Equals(other.Trim().TrimEnd('/', '#'), StringComparison.OrdinalIgnoreCase);

    /// Profiles of the config; the start URL of an `[sso-session x]` goes into the profiles
    /// that use it.
    public static Dictionary<string, Profile> ParseConfig(string text)
    {
        var profiles = new Dictionary<string, Profile>();
        var sessions = new Dictionary<string, string>();
        foreach (var (section, values) in Sections(text, ConfigKeys, ConfigPresence))
        {
            if (section.StartsWith("sso-session ", StringComparison.Ordinal))
            {
                if (values.GetValueOrDefault("sso_start_url") is { } start) sessions[section["sso-session ".Length..].Trim()] = start;
                continue;
            }
            var name = section == "default" ? "default" : section.StartsWith("profile ", StringComparison.Ordinal) ? section["profile ".Length..].Trim() : null;
            if (name is null) continue;
            profiles[name] = new Profile(name, values.GetValueOrDefault("sso_start_url"), values.GetValueOrDefault("sso_session"), values.GetValueOrDefault("role_arn"),
                values.ContainsKey("credential_process"), values.GetValueOrDefault("sso_account_id"), values.GetValueOrDefault("region"));
        }
        foreach (var (name, profile) in profiles.ToList())
            if (profile.SsoStartUrl is null && profile.SsoSession is { } session && sessions.TryGetValue(session, out var url)) profiles[name] = profile with { SsoStartUrl = url };
        return profiles;
    }

    /// Profiles of the credentials file, reduced to whether they hold session credentials and
    /// when those run out. The account comes from the key's ID, which is then dropped.
    public static Dictionary<string, Credentials> ParseCredentials(string text)
    {
        var result = new Dictionary<string, Credentials>();
        foreach (var (section, values) in Sections(text, CredentialKeys, CredentialPresence))
        {
            var expires = values.GetValueOrDefault("x_security_token_expires") ?? values.GetValueOrDefault("expiration") ?? values.GetValueOrDefault("aws_expiration");
            result[section] = new Credentials(values.ContainsKey("aws_session_token") || values.ContainsKey("aws_security_token"), expires is null ? null : ParseDate(expires),
                values.GetValueOrDefault("aws_access_key_id") is { } id ? AccountFromKeyId(id) : null, values.GetValueOrDefault("region"));
        }
        return result;
    }

    /// What is read of the files; nothing else is kept, not even for a moment in a list.
    public static readonly HashSet<string> ConfigKeys = ["sso_start_url", "sso_session", "role_arn", "sso_account_id", "region"];
    /// The key's ID is an identifier, not the secret: the account is worked out of it.
    public static readonly HashSet<string> CredentialKeys = ["x_security_token_expires", "expiration", "aws_expiration", "aws_access_key_id", "region"];
    /// Only whether they are there: a command line may hold a secret, and a token is one.
    static readonly HashSet<string> ConfigPresence = ["credential_process"], CredentialPresence = ["aws_session_token", "aws_security_token"];

    /// The portal and the end of an SSO cache file; its token is skipped, never read.
    public static SsoToken? ParseSsoToken(string json) => ParseSsoToken(Encoding.UTF8.GetBytes(json));

    public static SsoToken? ParseSsoToken(byte[] json)
    {
        var found = Pick(json, "startUrl", "expiresAt");
        return found.TryGetValue("startUrl", out var url) && found.TryGetValue("expiresAt", out var at) && ParseDate(at) is { } expires ? new SsoToken(url, expires) : null;
    }

    /// The end and the role of a CLI cache file; its keys are skipped, never read.
    public static CachedRole? ParseCachedRole(string json) => ParseCachedRole(Encoding.UTF8.GetBytes(json));

    public static CachedRole? ParseCachedRole(byte[] json)
    {
        var found = Pick(json, "Credentials.Expiration", "AssumedRoleUser.Arn");
        return found.TryGetValue("Credentials.Expiration", out var at) && ParseDate(at) is { } expires ? new CachedRole(found.GetValueOrDefault("AssumedRoleUser.Arn"), expires) : null;
    }

    /// The text values at these places of a JSON document ("Credentials.Expiration"). The
    /// others are stepped over without being made into text.
    public static Dictionary<string, string> Pick(byte[] json, params string[] wanted)
    {
        var found = new Dictionary<string, string>();
        var places = new Stack<string>();
        string? property = null;
        try
        {
            var reader = new Utf8JsonReader(json, new JsonReaderOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
            while (reader.Read())
            {
                switch (reader.TokenType)
                {
                    case JsonTokenType.PropertyName:
                        property = reader.GetString();
                        continue;
                    case JsonTokenType.StartObject or JsonTokenType.StartArray:
                        places.Push(property ?? "");
                        break;
                    case JsonTokenType.EndObject or JsonTokenType.EndArray:
                        if (places.Count > 0) places.Pop();
                        break;
                    case JsonTokenType.String when property is not null:
                        var place = string.Join('.', places.Reverse().Where(part => part.Length > 0).Append(property));
                        if (wanted.Contains(place)) found[place] = reader.GetString()!;
                        break;
                }
                property = null;
            }
        }
        catch (JsonException) { return []; }
        return found;
    }

    /// ISO 8601 with or without fractions, and with "Z", "+00:00" or the older " UTC". In UTC.
    public static DateTime? ParseDate(string text)
    {
        text = text.Trim();
        if (text.EndsWith("UTC", StringComparison.Ordinal)) text = text[..^3].Trim() + "Z";
        return DateTime.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var date) ? date : null;
    }

    /// Sections of an INI file: the header, then the values of the keys in `keep` (in lower
    /// case), and the keys in `present` with no value: that they are there is all that counts.
    public static List<(string Section, Dictionary<string, string> Values)> Sections(string text, IReadOnlySet<string> keep, IReadOnlySet<string> present)
    {
        var result = new List<(string, Dictionary<string, string>)>();
        Dictionary<string, string>? values = null;
        foreach (var raw in text.Replace("\r\n", "\n").Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line[0] is '#' or ';') continue;
            if (line[0] == '[' && line[^1] == ']')
            {
                values = [];
                result.Add((line[1..^1].Trim(), values));
                continue;
            }
            int equals = line.IndexOf('=');
            if (values is null || equals < 0) continue;
            var key = line[..equals].Trim().ToLowerInvariant();
            if (keep.Contains(key)) values[key] = line[(equals + 1)..].Trim();
            else if (present.Contains(key)) values[key] = "";
        }
        return result;
    }

    const string Base32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

    /// The account of an access key ID, worked out offline: keys of the current format carry
    /// it in bits 7 to 46 of their decoded body. The ID names the key; it is not the secret.
    public static string? AccountFromKeyId(string id)
    {
        var key = id.Trim();
        if (key.Length != 20 || !(key.StartsWith("AKIA", StringComparison.Ordinal) || key.StartsWith("ASIA", StringComparison.Ordinal)) || key[4..].Any(c => Base32.IndexOf(c) < 0)) return null;
        ulong bits = 0;
        foreach (char c in key.AsSpan(4, 10)) bits = (bits << 5) | (uint)Base32.IndexOf(c);
        ulong first = bits >> 2;
        // Older keys don't have it.
        if ((first & (1UL << 47)) == 0) return null;
        ulong account = (first & 0x7FFF_FFFF_FF80UL) >> 7;
        return account < 1_000_000_000_000UL ? account.ToString("D12", CultureInfo.InvariantCulture) : null;
    }

    /// "123456789012" of arn:aws:iam::123456789012:role/Name.
    public static string? AccountFromArn(string arn)
    {
        var parts = arn.Split(':');
        return parts.Length >= 5 && parts[0] == "arn" && parts[4].Length == 12 && parts[4].All(char.IsAsciiDigit) ? parts[4] : null;
    }

    /// "1234 5678 9012": easier to read and to compare.
    public static string Grouped(string account) => account.Length == 12 ? $"{account[..4]} {account[4..8]} {account[8..]}" : account;
}
