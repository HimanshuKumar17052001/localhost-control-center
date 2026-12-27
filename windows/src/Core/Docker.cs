using System.IO.Pipes;
using System.Net;
using System.Text.Json;

namespace Lcc;

public sealed record Container(string Id, string Name, string Image, string State, string Status, int[] Ports)
{
    /// Compose's project and service, from its labels; null for a container of its own.
    public string? Project { get; init; }
    public string? Service { get; init; }
    /// healthy, unhealthy or starting, as newer engines say it; older ones only in Status.
    public string? ReportedHealth { get; init; }

    public bool IsRunning => State is "running";
    /// Running, restarting or paused: it still has its published ports.
    public bool IsUp => State is "running" or "restarting" or "paused";
    public bool CanStart => State is "exited" or "created";
    public bool IsDown => State is "exited" or "dead";
    /// Ended by itself with an error, or goes up and down.
    public bool NeedsAttention => State is "restarting" or "dead" || (State == "exited" && !Status.StartsWith("Exited (0)") && !Status.StartsWith("Exited (137)") && !Status.StartsWith("Exited (143)"));
    public string ShortId => Id.Length > 12 ? Id[..12] : Id;

    /// "healthy", "unhealthy", "starting", or "" without a health check.
    public string Health => ReportedHealth?.ToLowerInvariant() is { Length: > 0 } reported and not "none" ? reported
        : Status.Contains("(unhealthy)", StringComparison.OrdinalIgnoreCase) ? "unhealthy"
        : Status.Contains("(health: starting)", StringComparison.OrdinalIgnoreCase) ? "starting"
        : Status.Contains("(healthy)", StringComparison.OrdinalIgnoreCase) ? "healthy" : "";
    public bool IsUnhealthy => Health == "unhealthy";

    /// From "Exited (137) 5 seconds ago" or "Restarting (1) 2 seconds ago".
    public int? ExitCode
    {
        get
        {
            foreach (var start in (string[])["Exited (", "Restarting ("])
                if (Status.StartsWith(start, StringComparison.Ordinal) && Status.IndexOf(')', start.Length) is > 0 and var end && int.TryParse(Status[start.Length..end], out int code)) return code;
            return null;
        }
    }

    /// "5 minutes ago" of "Exited (137) 5 minutes ago".
    public string? StatusAge => Status.StartsWith("Exited (", StringComparison.Ordinal) && Status.IndexOf(')') is > 0 and var end && Status[(end + 1)..].Trim() is { Length: > 0 } rest ? rest : null;

    /// "shop/api" for a container of a Compose project.
    public string? Compose => (Project, Service) switch { ({ } project, { } service) => $"{project}/{service}", ({ } project, null) => project, (null, { } service) => service, _ => null };
}

/// The Docker Engine's API on its named pipe. Nothing goes over the network.
public sealed class Docker : IDisposable
{
    static readonly string[] Pipes = ["docker_engine", "dockerDesktopLinuxEngine", "podman-machine-default"];
    HttpClient? client;
    string? pipe;

    /// The pipe of the engine that answered last, which tells whose it is.
    public string? Pipe => pipe;

    /// Null when no engine answers.
    public async Task<List<Container>?> List(CancellationToken cancel = default)
    {
        foreach (var name in pipe is null ? Pipes : [pipe, .. Pipes.Where(other => other != pipe)])
        {
            // Asking a pipe that is not there would wait for it to appear.
            if (!Exists(name)) continue;
            try
            {
                Connect(name);
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
                limit.CancelAfter(TimeSpan.FromSeconds(5));
                using var answer = await client!.GetAsync("containers/json?all=1", limit.Token);
                if (!answer.IsSuccessStatusCode) continue;
                return Parse(await answer.Content.ReadAsStringAsync(limit.Token));
            }
            catch (Exception error) when (error is HttpRequestException or IOException or TimeoutException or JsonException or UnauthorizedAccessException || (error is OperationCanceledException && !cancel.IsCancellationRequested)) { }
        }
        return null;
    }

    /// "start", "stop" or "restart". Returns what went wrong.
    public async Task<string?> Do(string action, Container container)
    {
        if (client is null) return "Docker is not running.";
        try
        {
            using var answer = await client.PostAsync($"containers/{container.Id}/{action}", null);
            // 304: it is in that state already.
            if (answer.IsSuccessStatusCode || answer.StatusCode == HttpStatusCode.NotModified) return null;
            var text = await answer.Content.ReadAsStringAsync();
            try { return JsonDocument.Parse(text).RootElement.GetProperty("message").GetString(); } catch { return $"Docker answered {(int)answer.StatusCode}."; }
        }
        catch (Exception error) { return error.Message; }
    }

    /// The details of one container; null when Docker did not answer in time.
    public async Task<ContainerDetails?> Inspect(string id, TimeSpan timeout) =>
        await Get($"containers/{Uri.EscapeDataString(id)}/json", timeout) is { } text ? ContainerDetails.Parse(text) : null;

    /// One stats sample: Docker measures for a moment, so it is asked only while the panel
    /// is open. Null when it did not answer in time.
    public async Task<StatsSample?> Stats(string id, TimeSpan timeout) =>
        await Get($"containers/{Uri.EscapeDataString(id)}/stats?stream=false&one-shot=true", timeout) is { } text ? ContainerStats.Parse(text) : null;

    async Task<string?> Get(string path, TimeSpan timeout)
    {
        if (client is not { } now) return null;
        try
        {
            using var limit = new CancellationTokenSource(timeout);
            using var answer = await now.GetAsync(path, limit.Token);
            return answer.IsSuccessStatusCode ? await answer.Content.ReadAsStringAsync(limit.Token) : null;
        }
        catch (Exception error) when (error is HttpRequestException or IOException or TimeoutException or OperationCanceledException or UnauthorizedAccessException) { return null; }
    }

    public static List<Container> Parse(string json)
    {
        using var document = JsonDocument.Parse(json);
        return document.RootElement.EnumerateArray().Select(item =>
        {
            string? Label(string name) => item.TryGetProperty("Labels", out var labels) && labels.ValueKind == JsonValueKind.Object && labels.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String && value.GetString() is { Length: > 0 } text ? text : null;
            return new Container(
                item.GetProperty("Id").GetString()!,
                item.TryGetProperty("Names", out var names) && names.ValueKind == JsonValueKind.Array && names.GetArrayLength() > 0 ? names[0].GetString()!.TrimStart('/') : item.GetProperty("Id").GetString()![..12],
                item.GetProperty("Image").GetString() ?? "",
                item.GetProperty("State").GetString() ?? "",
                item.GetProperty("Status").GetString() ?? "",
                item.TryGetProperty("Ports", out var ports) && ports.ValueKind == JsonValueKind.Array
                    ? ports.EnumerateArray().Where(port => port.TryGetProperty("PublicPort", out _)).Select(port => port.GetProperty("PublicPort").GetInt32()).Distinct().Order().ToArray() : [])
            {
                Project = Label("com.docker.compose.project"),
                Service = Label("com.docker.compose.service"),
                ReportedHealth = item.TryGetProperty("Health", out var health) && health.ValueKind == JsonValueKind.Object && health.TryGetProperty("Status", out var status) && status.ValueKind == JsonValueKind.String ? status.GetString() : null,
            };
        }).OrderBy(item => item.IsRunning ? 0 : item.NeedsAttention ? 1 : 2).ThenBy(item => item.Project ?? "", StringComparer.CurrentCultureIgnoreCase).ThenBy(item => item.Name).ToList();
    }

    static bool Exists(string name)
    {
        try { return Directory.EnumerateFiles(@"\\.\pipe\", name).Any(); } catch { return false; }
    }

    void Connect(string name)
    {
        if (pipe == name && client is not null) return;
        // The old one is not closed: it may still wait for a container to stop.
        pipe = name;
        client = new HttpClient(new SocketsHttpHandler
        {
            // Else .NET asks Windows for a proxy first, which may ask the network.
            UseProxy = false,
            ConnectCallback = async (_, cancel) =>
            {
                var stream = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
                await stream.ConnectAsync(2000, cancel);
                return stream;
            },
        }) { BaseAddress = new Uri("http://docker/"), Timeout = TimeSpan.FromMinutes(2) };
    }

    public void Dispose() => client?.Dispose();
}
