using System.Globalization;
using System.Text.Json;

namespace Lcc;

/// Why a container last stopped, from Docker inspect: its own out-of-memory flag, the exit
/// code and how often its restart policy started it again.
public sealed record ContainerExit(bool OomKilled = false, int? ExitCode = null, int? RestartCount = null)
{
    public string? Summary => ExitReason.Summary(ExitCode, OomKilled);
}

/// What the details of one container show, from `GET /containers/{id}/json`.
public sealed record ContainerDetails(string Id, string Name)
{
    public string? Image { get; init; }
    /// The entrypoint and its arguments, as Docker runs them.
    public string? Command { get; init; }
    public DateTime? Created { get; init; }
    /// Null when it never started.
    public DateTime? StartedAt { get; init; }
    /// Null while it runs: Docker keeps the last stop time after a restart.
    public DateTime? FinishedAt { get; init; }
    public string? State { get; init; }
    /// healthy, unhealthy or starting; null without a health check.
    public string? Health { get; init; }
    public int? RestartCount { get; init; }
    public int? ExitCode { get; init; }
    public bool OomKilled { get; init; }
    /// no, always, unless-stopped or on-failure.
    public string? RestartPolicy { get; init; }

    public ContainerExit Exit => new(OomKilled, ExitCode, RestartCount);

    public static ContainerDetails? Parse(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            var state = Child(root, "State");
            bool running = Child(state, "Running").ValueKind == JsonValueKind.True;
            var command = string.Join(' ', new[] { Text(root, "Path") }.Concat(Child(root, "Args") is { ValueKind: JsonValueKind.Array } args ? args.EnumerateArray().Select(arg => arg.ValueKind == JsonValueKind.String ? arg.GetString() : null) : []).Where(part => !string.IsNullOrEmpty(part)));
            return new ContainerDetails(Text(root, "Id") ?? "", (Text(root, "Name") ?? "").TrimStart('/'))
            {
                Image = Text(Child(root, "Config"), "Image"),
                Command = command.Length == 0 ? null : command,
                Created = DockerDate.Parse(Text(root, "Created")),
                StartedAt = DockerDate.Parse(Text(state, "StartedAt")),
                FinishedAt = running ? null : DockerDate.Parse(Text(state, "FinishedAt")),
                State = Text(state, "Status"),
                Health = Text(Child(state, "Health"), "Status") is { Length: > 0 } health ? health : null,
                RestartCount = Child(root, "RestartCount") is { ValueKind: JsonValueKind.Number } count && count.TryGetInt32(out int restarts) ? restarts : null,
                ExitCode = Child(state, "ExitCode") is { ValueKind: JsonValueKind.Number } code && code.TryGetInt32(out int exit) ? exit : null,
                OomKilled = Child(state, "OOMKilled").ValueKind == JsonValueKind.True,
                RestartPolicy = Text(Child(Child(root, "HostConfig"), "RestartPolicy"), "Name") is { Length: > 0 } policy ? policy : null,
            };
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException) { return null; }
    }

    /// "Running, healthy, up 2 hours", "Exited, 137: stopped by a kill signal, 5 min ago",
    /// "Created, never started".
    public string StateText(bool isRunning, DateTime now)
    {
        var state = State ?? "";
        var parts = new List<string> { state.Length == 0 ? "Unknown" : char.ToUpperInvariant(state[0]) + state[1..] };
        // Docker keeps the last health result after a stop; it means something only while it runs.
        if (isRunning && Health is { } health) parts.Add(health);
        if (isRunning && StartedAt is { } started) parts.Add($"up {DockerDate.Age(now - started)}");
        else if (FinishedAt is { } finished)
        {
            if (ExitReason.Summary(ExitCode, OomKilled) is { } reason) parts.Add(reason);
            parts.Add($"{DockerDate.Age(now - finished)} ago");
        }
        else if (StartedAt is null) parts.Add("never started");
        return string.Join(", ", parts);
    }

    static JsonElement Child(JsonElement element, string name) => element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var child) ? child : default;

    static string? Text(JsonElement element, string name) => Child(element, name) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;
}

/// Docker's times: RFC 3339 with up to nanoseconds. Its zero time means never.
public static class DockerDate
{
    public static DateTime? Parse(string? text)
    {
        if (string.IsNullOrEmpty(text)) return null;
        // .NET reads up to seven digits of a second.
        int dot = text.IndexOf('.');
        if (dot > 0)
        {
            int end = dot + 1;
            while (end < text.Length && char.IsAsciiDigit(text[end])) end++;
            if (end - dot - 1 > 7) text = text[..(dot + 8)] + text[end..];
        }
        if (!DateTime.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var date) || date.Year <= 1) return null;
        return date;
    }

    /// "45 s", "5 min", "2 hours", "1 day", as on the Mac.
    public static string Age(TimeSpan time)
    {
        int seconds = (int)Math.Max(0, time.TotalSeconds);
        if (seconds < 60) return $"{seconds} s";
        if (seconds < 3600) return $"{seconds / 60} min";
        if (seconds < 86_400) return seconds / 3600 is 1 ? "1 hour" : $"{seconds / 3600} hours";
        return seconds / 86_400 is 1 ? "1 day" : $"{seconds / 86_400} days";
    }
}

/// Exit codes in words. Out of memory is said only when Docker says so: 137 alone means
/// "killed", which is what a stop that took too long looks like as well.
public static class ExitReason
{
    /// 128 + the signal a container usually dies of.
    static readonly Dictionary<int, string> Known = new() { [137] = "stopped by a kill signal", [143] = "asked to stop", [139] = "crashed (segmentation fault)", [134] = "crashed (aborted)", [130] = "interrupted" };

    public static string? Summary(int? code, bool oomKilled)
    {
        if (oomKilled) return "Out of memory (reported by Docker)";
        return code switch
        {
            null => null,
            0 => "Exit 0: it finished",
            1 => "Exit 1: the app crashed",
            { } other when Known.TryGetValue(other, out var meaning) => $"{other}: {meaning}",
            { } other => $"Exited with code {other}",
        };
    }

    /// "Last exit 137: stopped by a kill signal", for one that keeps restarting.
    public static string? LastExit(int? code, bool oomKilled)
    {
        if (code is not { } exit) return oomKilled ? "Last exit: out of memory (reported by Docker)" : null;
        if (oomKilled) return $"Last exit {exit}: out of memory (reported by Docker)";
        var meaning = exit switch { 0 => "it finished", 1 => "the app crashed", _ => Known.GetValueOrDefault(exit) };
        return meaning is null ? $"Last exit {exit}" : $"Last exit {exit}: {meaning}";
    }
}

public enum ContainerAlertKind { Exited, Restarting, Unhealthy }

/// Something about a container worth a toast.
public sealed record ContainerAlert(ContainerAlertKind Kind, string Id, string Name, int? ExitCode = null)
{
    /// A stop that was asked for (0, or 143 for `docker stop`) is news; anything else is a problem.
    public bool IsError => Kind switch
    {
        ContainerAlertKind.Exited => ExitCode is not (0 or 143),
        ContainerAlertKind.Restarting => ExitCode != 0,
        _ => true,
    };

    /// "api exited (137)", "api restarting (exit 1)", "db is unhealthy".
    public string Message => Kind switch
    {
        ContainerAlertKind.Exited => ExitCode is { } code ? $"{Name} exited ({code})" : $"{Name} stopped",
        ContainerAlertKind.Restarting => ExitCode is { } code ? $"{Name} restarting (exit {code})" : $"{Name} is restarting",
        _ => $"{Name} is unhealthy",
    };
}

/// Turns one container list after another into alerts, by the Mac's rules
/// (ContainerAlertTracker.swift):
///
/// - The first list after the start, or after Docker was gone, only says how things are.
/// - A container stopped, started or restarted from the app raises nothing for 15 s.
/// - An exit waits one list: it counts only if the container is still there and still down,
///   so `docker compose down` (stop, then remove) and `docker restart` raise nothing.
/// - A problem that repeats (a restart loop, a failing health check) says so at once, then
///   after 5 min, 15 min and every hour; after 10 healthy minutes it starts over.
/// - An acknowledged container says nothing until it has been healthy for 10 minutes.
public sealed class ContainerAlertTracker
{
    public static readonly TimeSpan Quiet = TimeSpan.FromSeconds(15), Recovery = TimeSpan.FromMinutes(10), TroubleHold = TimeSpan.FromSeconds(8);
    static readonly TimeSpan[] Backoff = [TimeSpan.FromMinutes(5), TimeSpan.FromMinutes(15), TimeSpan.FromHours(1)];

    List<Container>? baseline;
    readonly Dictionary<string, DateTime> quietUntil = [];
    List<ContainerAlert> held = [];
    readonly Dictionary<string, (int Count, DateTime Last)> repeats = [];
    readonly Dictionary<string, DateTime> healthySince = [], lastTrouble = [];

    /// Containers the user has seen about.
    public HashSet<string> Acknowledged { get; } = [];
    /// Containers that raised a problem and are still down, restarting or unhealthy.
    public HashSet<string> Alerted { get; } = [];

    public void Suppress(string id, DateTime now) => quietUntil[id] = now + Quiet;

    public void Acknowledge(string id)
    {
        Acknowledged.Add(id);
        Alerted.Remove(id);
        held.RemoveAll(alert => alert.Id == id);
    }

    /// Restarting or unhealthy in a list of the last few seconds: a restart loop's short
    /// runs don't make it look fine.
    public bool IsTroubled(string id, DateTime now) => lastTrouble.TryGetValue(id, out var last) && now - last <= TroubleHold;

    /// Red in the bar: unhealthy, restarting, or down after it raised a problem.
    public bool NeedsAttention(Container container, DateTime now) => !Acknowledged.Contains(container.Id)
        && (IsTroubled(container.Id, now) || container.State == "restarting" || (container.IsRunning && container.IsUnhealthy) || (Alerted.Contains(container.Id) && container.IsDown));

    /// The row offers to stop its alerts.
    public bool CanAcknowledge(Container container, DateTime now) => !Acknowledged.Contains(container.Id)
        && (IsTroubled(container.Id, now) || Alerted.Contains(container.Id) || container.State == "restarting" || (container.IsRunning && container.IsUnhealthy));

    /// Takes one list of containers and gives the alerts to show now.
    public List<ContainerAlert> Ingest(List<Container> containers, DateTime now)
    {
        foreach (var id in quietUntil.Where(item => item.Value <= now).Select(item => item.Key).ToList()) quietUntil.Remove(id);
        var byId = containers.GroupBy(item => item.Id).ToDictionary(group => group.Key, group => group.First());
        Recover(byId, now);
        bool Silenced(string id) => quietUntil.ContainsKey(id) || Acknowledged.Contains(id);

        // Exits of the list before count only if the container is still there and still down.
        var alerts = held.Where(alert => !Silenced(alert.Id) && byId.TryGetValue(alert.Id, out var container) && container.IsDown).ToList();
        held = [];
        if (baseline is not null)
        {
            var before = baseline.GroupBy(item => item.Id).ToDictionary(group => group.Key, group => group.First());
            foreach (var container in containers)
            {
                if (Silenced(container.Id) || !before.TryGetValue(container.Id, out var last)) continue;
                bool wasRunning = last.State is "running" or "restarting";
                if (wasRunning && container.IsDown) held.Add(new ContainerAlert(ContainerAlertKind.Exited, container.Id, container.Name, container.ExitCode));
                else if (last.State == "running" && container.State == "restarting") { if (Repeat(container.Id, now)) alerts.Add(new ContainerAlert(ContainerAlertKind.Restarting, container.Id, container.Name, container.ExitCode)); }
                else if (container.IsUnhealthy && !last.IsUnhealthy && Repeat(container.Id, now)) alerts.Add(new ContainerAlert(ContainerAlertKind.Unhealthy, container.Id, container.Name));
            }
        }
        baseline = containers;
        foreach (var alert in alerts.Where(alert => alert.IsError)) Alerted.Add(alert.Id);
        Alerted.RemoveWhere(id => !byId.TryGetValue(id, out var container) || !(container.IsDown || container.State == "restarting" || container.IsUnhealthy));
        return alerts;
    }

    /// Docker was gone: what changed meanwhile is not news when it is back.
    public void Reset()
    {
        baseline = null;
        held = [];
        lastTrouble.Clear();
        Alerted.Clear();
    }

    bool Repeat(string id, DateTime now)
    {
        if (!repeats.TryGetValue(id, out var last)) { repeats[id] = (1, now); return true; }
        if (now - last.Last < Backoff[Math.Min(last.Count - 1, Backoff.Length - 1)]) return false;
        repeats[id] = (last.Count + 1, now);
        return true;
    }

    /// Running and healthy for 10 minutes: a fresh start, and no longer acknowledged.
    void Recover(Dictionary<string, Container> byId, DateTime now)
    {
        foreach (var (id, container) in byId)
        {
            if (container.State == "restarting" || (container.IsRunning && container.IsUnhealthy)) lastTrouble[id] = now;
            if (container.IsRunning && !container.IsUnhealthy)
            {
                var since = healthySince.TryGetValue(id, out var start) ? start : healthySince[id] = now;
                if (now - since >= Recovery) { repeats.Remove(id); Acknowledged.Remove(id); }
            }
            else healthySince.Remove(id);
        }
        // A container that is gone takes what was known of it along.
        foreach (var map in (System.Collections.IDictionary[])[repeats, healthySince, lastTrouble])
            foreach (var id in map.Keys.Cast<string>().Where(id => !byId.ContainsKey(id)).ToList()) map.Remove(id);
        Acknowledged.RemoveWhere(id => !byId.ContainsKey(id));
    }
}

/// The toasts for the alerts of one list, as on the Mac (FlashAlert.swift). More than two
/// at once (`docker compose stop`) are one toast.
public static class ContainerToasts
{
    /// From this many restarts, a loop reads "api restarted 4 times".
    public const int RestartLoop = 3;

    public static List<(Toast Toast, string[] Ids)> For(List<ContainerAlert> alerts, IReadOnlyDictionary<string, ContainerExit> exits)
    {
        if (alerts.Count == 0) return [];
        if (alerts.Count <= 2) return alerts.Select(alert => (One(alert, exits.GetValueOrDefault(alert.Id)), new[] { alert.Id })).ToList();
        int count = alerts.Count;
        var title = alerts.All(alert => alert.Kind == ContainerAlertKind.Exited) ? $"{count} containers stopped"
            : alerts.All(alert => alert.Kind == ContainerAlertKind.Restarting) ? $"{count} containers restarting"
            : alerts.All(alert => alert.Kind == ContainerAlertKind.Unhealthy) ? $"{count} containers are unhealthy" : $"{count} container problems";
        return [(new Toast(title, null, string.Join(", ", alerts.Select(alert => alert.Message)), alerts.Any(alert => alert.IsError) ? ToastKind.Failed : ToastKind.Info, Section: "Containers"), alerts.Select(alert => alert.Id).ToArray())];
    }

    /// "api stopped" · "137" · "Out of memory (reported by Docker)". Without Docker's
    /// answer, the code alone.
    public static Toast One(ContainerAlert alert, ContainerExit? exit)
    {
        var kind = alert.IsError ? ToastKind.Failed : ToastKind.Info;
        switch (alert.Kind)
        {
            case ContainerAlertKind.Exited:
            {
                var code = exit?.ExitCode ?? alert.ExitCode;
                var reason = exit?.Summary ?? (code is { } value ? $"Exited with code {value}" : "Its main process ended");
                return new Toast($"{alert.Name} stopped", code?.ToString(CultureInfo.InvariantCulture), reason, kind, Section: "Containers");
            }
            case ContainerAlertKind.Restarting:
            {
                var code = exit?.ExitCode ?? alert.ExitCode;
                int restarts = exit?.RestartCount ?? 0;
                var title = restarts >= RestartLoop ? $"{alert.Name} restarted {restarts} times" : $"{alert.Name} is restarting";
                return new Toast(title, code?.ToString(CultureInfo.InvariantCulture), ExitReason.LastExit(code, exit?.OomKilled ?? false) ?? "Its restart policy starts it again", kind, Section: "Containers");
            }
            default:
                return new Toast(alert.Message, null, "Its health check fails", ToastKind.Warning, Section: "Containers");
        }
    }
}
