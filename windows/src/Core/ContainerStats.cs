using System.Globalization;
using System.Text.Json;

namespace Lcc;

/// The parts of one `GET /containers/{id}/stats` answer the app uses. A Linux engine (Docker
/// Desktop, Podman) and Windows containers answer in different shapes: either set of
/// fields may be missing.
public sealed record StatsSample
{
    public DateTime? Read { get; init; }
    /// CPU time the container used: nanoseconds on Linux, 100 ns on Windows.
    public ulong? TotalCpu { get; init; }
    /// Linux only: CPU time of the whole machine, and its processors.
    public ulong? SystemCpu { get; init; }
    public int? OnlineCpus { get; init; }
    /// Windows only: the processors the container may use.
    public int? NumProcs { get; init; }
    /// The sample before, when Docker took one (`one-shot` is not known to older engines).
    public DateTime? PreRead { get; init; }
    public ulong? PreTotalCpu { get; init; }
    public ulong? PreSystemCpu { get; init; }
    public ulong? MemoryUsage { get; init; }
    /// Page cache the kernel may take back, which `docker stats` leaves out.
    public ulong? Reclaimable { get; init; }
    public ulong? MemoryLimit { get; init; }
    /// Windows only: the memory that is the container's own.
    public ulong? PrivateWorkingSet { get; init; }
    public ulong? NetworkIn { get; init; }
    public ulong? NetworkOut { get; init; }
    public ulong? DiskRead { get; init; }
    public ulong? DiskWritten { get; init; }
    public ulong? Processes { get; init; }
}

/// What a running container uses, as `docker stats` shows it.
public sealed record ContainerUsage(double? CpuPercent, ulong? MemoryUsed, ulong? MemoryLimit)
{
    public ulong? NetworkIn { get; init; }
    public ulong? NetworkOut { get; init; }
    public ulong? DiskRead { get; init; }
    public ulong? DiskWritten { get; init; }
    public ulong? Processes { get; init; }
}

/// Docker's stats in numbers, as the Mac app works them out (ContainerStats.swift).
public static class ContainerStats
{
    public static StatsSample? Parse(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            var cpu = Child(root, "cpu_stats");
            var before = Child(root, "precpu_stats");
            var memory = Child(root, "memory_stats");
            var detail = Child(memory, "stats");
            ulong? received = null, sent = null;
            if (Child(root, "networks") is { ValueKind: JsonValueKind.Object } networks)
                foreach (var network in networks.EnumerateObject())
                {
                    received = (received ?? 0) + (Number(network.Value, "rx_bytes") ?? 0);
                    sent = (sent ?? 0) + (Number(network.Value, "tx_bytes") ?? 0);
                }
            ulong? read = null, written = null;
            if (Child(Child(root, "blkio_stats"), "io_service_bytes_recursive") is { ValueKind: JsonValueKind.Array } entries)
                foreach (var entry in entries.EnumerateArray())
                {
                    var op = entry.TryGetProperty("op", out var name) && name.ValueKind == JsonValueKind.String ? name.GetString()?.ToLowerInvariant() : null;
                    if (op == "read") read = (read ?? 0) + (Number(entry, "value") ?? 0);
                    else if (op == "write") written = (written ?? 0) + (Number(entry, "value") ?? 0);
                }
            var storage = Child(root, "storage_stats");
            int? perCpu = Child(Child(cpu, "cpu_usage"), "percpu_usage") is { ValueKind: JsonValueKind.Array } list && list.GetArrayLength() > 0 ? list.GetArrayLength() : null;
            return new StatsSample
            {
                Read = DockerDate.Parse(Text(root, "read")),
                PreRead = DockerDate.Parse(Text(root, "preread")),
                TotalCpu = Number(Child(cpu, "cpu_usage"), "total_usage"),
                SystemCpu = Number(cpu, "system_cpu_usage"),
                OnlineCpus = (int?)Number(cpu, "online_cpus") is > 0 and var online ? online : perCpu,
                NumProcs = (int?)Number(root, "num_procs") is > 0 and var processors ? processors : null,
                PreTotalCpu = Number(Child(before, "cpu_usage"), "total_usage"),
                PreSystemCpu = Number(before, "system_cpu_usage"),
                MemoryUsage = Number(memory, "usage"),
                Reclaimable = Number(detail, "inactive_file") ?? Number(detail, "total_inactive_file") ?? Number(detail, "cache"),
                MemoryLimit = Number(memory, "limit"),
                PrivateWorkingSet = Number(memory, "privateworkingset"),
                NetworkIn = received,
                NetworkOut = sent,
                DiskRead = read ?? Number(storage, "read_size_bytes"),
                DiskWritten = written ?? Number(storage, "write_size_bytes"),
                Processes = Number(Child(root, "pids_stats"), "current"),
            };
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException or FormatException) { return null; }
    }

    /// CPU use between two samples the app took, in percent of one processor, as `docker
    /// stats` shows it. With `one-shot` Docker leaves its own earlier sample empty, so
    /// the one before comes from the app; without one, Docker's is used. Null for the
    /// first sample, and when a counter went backwards (it restarted).
    public static double? CpuPercent(StatsSample? previous, StatsSample current)
    {
        previous ??= current.PreTotalCpu is > 0 ? new StatsSample { Read = current.PreRead, TotalCpu = current.PreTotalCpu, SystemCpu = current.PreSystemCpu } : null;
        if (previous?.TotalCpu is not { } before || current.TotalCpu is not { } now || now < before) return null;
        // A Linux engine: the share of the whole machine's time, times its processors.
        if (current.SystemCpu is { } system && previous.SystemCpu is { } systemBefore)
        {
            if (system <= systemBefore || current.OnlineCpus is not { } cpus) return null;
            return (double)(now - before) / (system - systemBefore) * cpus * 100;
        }
        // Windows containers: time used in 100 ns steps, of the steps its processors had.
        if (current.NumProcs is { } processors && current.Read is { } at && previous.Read is { } atBefore && at > atBefore)
            return (double)(now - before) / ((at - atBefore).Ticks * (double)processors) * 100;
        return null;
    }

    /// Memory in use without the page cache; on Windows, its private working set.
    public static ulong? MemoryUsed(StatsSample sample)
    {
        if (sample.MemoryUsage is { } usage)
        {
            var reclaimable = sample.Reclaimable ?? 0;
            return usage > reclaimable ? usage - reclaimable : 0;
        }
        return sample.PrivateWorkingSet;
    }

    public static ContainerUsage Usage(StatsSample? previous, StatsSample current) => new(CpuPercent(previous, current), MemoryUsed(current), current.MemoryLimit is > 0 ? current.MemoryLimit : null)
    {
        NetworkIn = current.NetworkIn, NetworkOut = current.NetworkOut, DiskRead = current.DiskRead, DiskWritten = current.DiskWritten, Processes = current.Processes,
    };

    /// "0.4%", "12%"; "–" when unknown.
    public static string Percent(double? percent) => percent is not { } value || !double.IsFinite(value) ? "–"
        : Math.Max(value, 0) is var shown && shown < 10 ? shown.ToString("0.0", CultureInfo.CurrentCulture) + "%" : shown.ToString("0", CultureInfo.CurrentCulture) + "%";

    /// "45.3 MiB / 1.5 GiB", "45.3 MiB" without a limit, "–" when unknown.
    public static string Memory(ulong? used, ulong? limit) => used is not { } bytes ? "–" : limit is > 0 ? $"{Bytes(bytes)} / {Bytes(limit.Value)}" : Bytes(bytes);

    public static string Bytes(ulong bytes)
    {
        double mib = bytes / (1024.0 * 1024.0);
        if (mib >= 1024) return (mib / 1024).ToString("0.0", CultureInfo.CurrentCulture) + " GiB";
        return mib.ToString(mib >= 100 ? "0" : "0.0", CultureInfo.CurrentCulture) + " MiB";
    }

    static JsonElement Child(JsonElement element, string name) => element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var child) ? child : default;

    static string? Text(JsonElement element, string name) => Child(element, name) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;

    static ulong? Number(JsonElement element, string name) => Child(element, name) is { ValueKind: JsonValueKind.Number } value && value.TryGetUInt64(out var number) ? number : null;
}
