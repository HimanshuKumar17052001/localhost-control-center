using System.IO.Pipes;
using System.Net;
using System.Text.Json;

namespace Lcc;

public sealed record Container(string Id, string Name, string Image, string State, string Status, int[] Ports)
{
    public bool IsRunning => State is "running";
    /// Ended by itself with an error, or goes up and down.
    public bool NeedsAttention => State is "restarting" or "dead" || (State == "exited" && !Status.StartsWith("Exited (0)") && !Status.StartsWith("Exited (137)") && !Status.StartsWith("Exited (143)"));
}

/// The Docker Engine's API on its named pipe. Nothing goes over the network.
public sealed class Docker : IDisposable
{
    static readonly string[] Pipes = ["docker_engine", "dockerDesktopLinuxEngine", "podman-machine-default"];
    HttpClient? client;
    string? pipe;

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

    public static List<Container> Parse(string json)
    {
        using var document = JsonDocument.Parse(json);
        return document.RootElement.EnumerateArray().Select(item => new Container(
            item.GetProperty("Id").GetString()!,
            item.TryGetProperty("Names", out var names) && names.ValueKind == JsonValueKind.Array && names.GetArrayLength() > 0 ? names[0].GetString()!.TrimStart('/') : item.GetProperty("Id").GetString()![..12],
            item.GetProperty("Image").GetString() ?? "",
            item.GetProperty("State").GetString() ?? "",
            item.GetProperty("Status").GetString() ?? "",
            item.TryGetProperty("Ports", out var ports) && ports.ValueKind == JsonValueKind.Array
                ? ports.EnumerateArray().Where(port => port.TryGetProperty("PublicPort", out _)).Select(port => port.GetProperty("PublicPort").GetInt32()).Distinct().Order().ToArray() : []
        )).OrderBy(item => item.IsRunning ? 0 : item.NeedsAttention ? 1 : 2).ThenBy(item => item.Name).ToList();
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
