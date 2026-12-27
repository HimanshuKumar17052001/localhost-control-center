using System.Globalization;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// Containers as the Mac shows them: Compose, CPU and memory, details, and alerts by the
/// same rules, with a clock the test moves.
[TestClass]
public class ContainerTests
{
    static readonly DateTime Start = new(2026, 12, 27, 10, 0, 0, DateTimeKind.Utc);

    static Container Box(string id, string state, string status, string? name = null) => new(id, name ?? id, "img", state, status, []);

    [TestMethod]
    public void ComposeLabelsHealthAndTheExitCode()
    {
        var list = Docker.Parse("""
            [{"Id":"aaaaaaaaaaaaaaaa1","Names":["/shop-api-1"],"Image":"shop/api","State":"running","Status":"Up 2 hours (unhealthy)","Labels":{"com.docker.compose.project":"shop","com.docker.compose.service":"api"}},
             {"Id":"bbbbbbbbbbbbbbbb2","Names":["/db"],"Image":"postgres","State":"running","Status":"Up 1 hour","Health":{"Status":"starting","FailingStreak":0},"Labels":{}},
             {"Id":"cccccccccccccccc3","Names":["/worker"],"Image":"x","State":"exited","Status":"Exited (137) 5 minutes ago","Labels":null},
             {"Id":"dddddddddddddddd4","Names":["/loop"],"Image":"x","State":"restarting","Status":"Restarting (1) 2 seconds ago"}]
            """);
        var api = list.Single(item => item.Name == "shop-api-1");
        Assert.AreEqual(("shop", "api", "shop/api", "unhealthy"), (api.Project, api.Service, api.Compose, api.Health));
        Assert.IsTrue(api.IsUnhealthy);
        var db = list.Single(item => item.Name == "db");
        Assert.AreEqual(("starting", null, "bbbbbbbbbbbb"), (db.Health, db.Compose, db.ShortId), "newer engines say the health in a field of its own");
        var worker = list.Single(item => item.Name == "worker");
        Assert.AreEqual((137, "5 minutes ago", true, true), (worker.ExitCode, worker.StatusAge, worker.IsDown, worker.CanStart));
        Assert.AreEqual(1, list.Single(item => item.Name == "loop").ExitCode);
        Assert.AreEqual("", Box("e", "running", "Up 3 s").Health);
        Assert.AreEqual("", (Box("e", "running", "Up 3 s") with { ReportedHealth = "none" }).Health);
    }

    [TestMethod]
    public void CpuAndMemoryOfALinuxEngine()
    {
        string Sample(ulong total, ulong system) => $$$"""
            {"read":"2026-12-27T10:00:01.123456789Z","cpu_stats":{"cpu_usage":{"total_usage":{{{total}}}},"system_cpu_usage":{{{system}}},"online_cpus":4},
             "precpu_stats":{"cpu_usage":{"total_usage":0},"system_cpu_usage":0},
             "memory_stats":{"usage":104857600,"limit":2147483648,"stats":{"inactive_file":20971520}},
             "networks":{"eth0":{"rx_bytes":1000,"tx_bytes":200},"eth1":{"rx_bytes":24,"tx_bytes":0}},
             "blkio_stats":{"io_service_bytes_recursive":[{"op":"Read","value":4096},{"op":"Write","value":8192},{"op":"read","value":4096}]},
             "pids_stats":{"current":7}}
            """;
        var first = ContainerStats.Parse(Sample(1_000_000_000, 100_000_000_000))!;
        var second = ContainerStats.Parse(Sample(1_500_000_000, 110_000_000_000))!;
        Assert.IsNull(ContainerStats.CpuPercent(null, first), "one-shot leaves Docker's own sample empty: it needs two");
        Assert.AreEqual(20.0, ContainerStats.CpuPercent(first, second)!.Value, 1e-9, "0.5 s of 10 s, on 4 processors");
        Assert.IsNull(ContainerStats.CpuPercent(second, first), "a counter that went back: it restarted");
        var usage = ContainerStats.Usage(first, second);
        Assert.AreEqual((80UL * 1024 * 1024, 2048UL * 1024 * 1024), (usage.MemoryUsed!.Value, usage.MemoryLimit!.Value), "without the page cache");
        Assert.AreEqual((1024UL, 200UL, 8192UL, 8192UL, 7UL), (usage.NetworkIn!.Value, usage.NetworkOut!.Value, usage.DiskRead!.Value, usage.DiskWritten!.Value, usage.Processes!.Value));
        Assert.AreEqual(new DateTime(2026, 12, 27, 10, 0, 1, DateTimeKind.Utc).AddTicks(1234567), first.Read);
    }

    [TestMethod]
    public void AnEngineWithoutOneShotGivesItsOwnSampleBefore()
    {
        var sample = ContainerStats.Parse("""
            {"cpu_stats":{"cpu_usage":{"total_usage":3000,"percpu_usage":[1,2]},"system_cpu_usage":20000},"precpu_stats":{"cpu_usage":{"total_usage":1000},"system_cpu_usage":10000},"memory_stats":{"usage":5,"stats":{"cache":9}}}
            """)!;
        Assert.AreEqual(40.0, ContainerStats.CpuPercent(null, sample)!.Value, 1e-9, "2 of 10 parts, on the 2 processors it lists");
        Assert.AreEqual(0UL, ContainerStats.MemoryUsed(sample), "never below nothing");
        Assert.IsNull(ContainerStats.Usage(null, sample).MemoryLimit);
    }

    [TestMethod]
    public void CpuAndMemoryOfWindowsContainers()
    {
        // Windows counts in 100 ns steps and says how many processors the container has.
        string Sample(string read, ulong total) => $$$"""
            {"read":"{{{read}}}","preread":"0001-01-01T00:00:00Z","num_procs":2,"cpu_stats":{"cpu_usage":{"total_usage":{{{total}}},"usage_in_kernelmode":1}},"precpu_stats":{"cpu_usage":{"total_usage":0}},
             "memory_stats":{"commitbytes":900,"privateworkingset":52428800},"storage_stats":{"read_size_bytes":10,"write_size_bytes":20}}
            """;
        var first = ContainerStats.Parse(Sample("2026-12-27T10:00:00Z", 10_000_000))!;
        var second = ContainerStats.Parse(Sample("2026-12-27T10:00:02Z", 14_000_000))!;
        Assert.AreEqual(10.0, ContainerStats.CpuPercent(first, second)!.Value, 1e-9, "0.4 s of 2 s on 2 processors");
        var usage = ContainerStats.Usage(first, second);
        Assert.AreEqual((52428800UL, (ulong?)null, 10UL, 20UL), (usage.MemoryUsed!.Value, usage.MemoryLimit, usage.DiskRead!.Value, usage.DiskWritten!.Value));
        Assert.IsNull(ContainerStats.Parse("[]"));
        Assert.IsNull(ContainerStats.Parse("not json"));
    }

    [TestMethod]
    public void NumbersAsTheMacShowsThem()
    {
        var culture = CultureInfo.CurrentCulture;
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        try
        {
            Assert.AreEqual(("0.4%", "12%", "–", "0.0%"), (ContainerStats.Percent(0.42), ContainerStats.Percent(12.4), ContainerStats.Percent(null), ContainerStats.Percent(-1)));
            Assert.AreEqual(("45.3 MiB / 1.5 GiB", "120 MiB", "–"), (ContainerStats.Memory(47_500_000, 1_610_612_736), ContainerStats.Memory(125_829_120, null), ContainerStats.Memory(null, 5)));
            Assert.AreEqual(("45 s", "5 min", "1 hour", "3 hours", "2 days"), (DockerDate.Age(TimeSpan.FromSeconds(45)), DockerDate.Age(TimeSpan.FromMinutes(5.5)), DockerDate.Age(TimeSpan.FromMinutes(61)), DockerDate.Age(TimeSpan.FromHours(3)), DockerDate.Age(TimeSpan.FromDays(2))));
        }
        finally { CultureInfo.CurrentCulture = culture; }
    }

    [TestMethod]
    public void TheDetailsOfOne()
    {
        var details = ContainerDetails.Parse("""
            {"Id":"abc","Name":"/api","Created":"2026-12-27T08:00:00.123456789Z","Path":"node","Args":["server.js","--port","3000"],
             "State":{"Status":"exited","Running":false,"StartedAt":"2026-12-27T09:00:00Z","FinishedAt":"2026-12-27T09:55:00Z","ExitCode":137,"OOMKilled":true,"Health":{"Status":"unhealthy"}},
             "RestartCount":4,"Config":{"Image":"shop/api:1"},"HostConfig":{"RestartPolicy":{"Name":"on-failure"}}}
            """)!;
        Assert.AreEqual(("api", "shop/api:1", "node server.js --port 3000", 4, "on-failure"), (details.Name, details.Image, details.Command, details.RestartCount, details.RestartPolicy));
        Assert.AreEqual(new ContainerExit(true, 137, 4), details.Exit);
        Assert.AreEqual("Exited, Out of memory (reported by Docker), 5 min ago", details.StateText(false, Start));
        var running = ContainerDetails.Parse("""{"Id":"x","Name":"/db","State":{"Status":"running","Running":true,"StartedAt":"2026-12-27T08:00:00Z","FinishedAt":"2026-12-27T07:00:00Z","Health":{"Status":"healthy"}},"HostConfig":{"RestartPolicy":{"Name":""}}}""")!;
        Assert.IsNull(running.FinishedAt, "the last stop counts only while it is stopped");
        Assert.IsNull(running.RestartPolicy);
        Assert.AreEqual("Running, healthy, up 2 hours", running.StateText(true, Start));
        var never = ContainerDetails.Parse("""{"Id":"x","Name":"/new","State":{"Status":"created","Running":false,"StartedAt":"0001-01-01T00:00:00Z","FinishedAt":"0001-01-01T00:00:00Z"}}""")!;
        Assert.AreEqual("Created, never started", never.StateText(false, Start));
        Assert.IsNull(ContainerDetails.Parse("oops"));
    }

    [TestMethod]
    public void ExitCodesInWords()
    {
        Assert.AreEqual("Out of memory (reported by Docker)", ExitReason.Summary(137, true));
        Assert.AreEqual("137: stopped by a kill signal", ExitReason.Summary(137, false), "137 alone is a kill, not out of memory");
        Assert.AreEqual(("143: asked to stop", "139: crashed (segmentation fault)", "Exit 1: the app crashed", "Exited with code 3"), (ExitReason.Summary(143, false), ExitReason.Summary(139, false), ExitReason.Summary(1, false), ExitReason.Summary(3, false)));
        Assert.AreEqual(("Last exit 137: stopped by a kill signal", "Last exit 3", null), (ExitReason.LastExit(137, false), ExitReason.LastExit(3, false), ExitReason.LastExit(null, false)));
    }

    [TestMethod]
    public void AnExitWaitsOneListAndOnlyCountsWhenItStaysDown()
    {
        var tracker = new ContainerAlertTracker();
        Assert.AreEqual(0, tracker.Ingest([Box("a", "running", "Up 1 h"), Box("b", "running", "Up 1 h"), Box("c", "running", "Up 1 h")], Start).Count, "the first list only says how things are");
        Assert.AreEqual(0, tracker.Ingest([Box("a", "exited", "Exited (3) 1 second ago"), Box("b", "exited", "Exited (0) 1 second ago"), Box("c", "exited", "Exited (137) now")], Start.AddSeconds(5)).Count, "held for one list");
        // compose down removed b; c came back (docker restart).
        var alerts = tracker.Ingest([Box("a", "exited", "Exited (3) 6 seconds ago"), Box("c", "running", "Up 1 second")], Start.AddSeconds(10));
        Assert.AreEqual(1, alerts.Count);
        Assert.AreEqual(new ContainerAlert(ContainerAlertKind.Exited, "a", "a", 3), alerts[0]);
        Assert.IsTrue(alerts[0].IsError);
        Assert.IsTrue(tracker.NeedsAttention(Box("a", "exited", "Exited (3)"), Start.AddSeconds(10)), "red while it stays down");
        Assert.IsFalse(new ContainerAlert(ContainerAlertKind.Exited, "b", "b", 143).IsError, "docker stop is news, not a problem");
    }

    [TestMethod]
    public void WhatTheAppDidItselfRaisesNothing()
    {
        var tracker = new ContainerAlertTracker();
        tracker.Ingest([Box("a", "running", "Up")], Start);
        tracker.Suppress("a", Start);
        tracker.Ingest([Box("a", "exited", "Exited (143)")], Start.AddSeconds(3));
        Assert.AreEqual(0, tracker.Ingest([Box("a", "exited", "Exited (143)")], Start.AddSeconds(8)).Count);
        tracker.Ingest([Box("a", "running", "Up")], Start.AddSeconds(30));
        tracker.Ingest([Box("a", "exited", "Exited (2)")], Start.AddSeconds(35));
        Assert.AreEqual(1, tracker.Ingest([Box("a", "exited", "Exited (2)")], Start.AddSeconds(40)).Count, "after 15 s it counts again");
    }

    [TestMethod]
    public void ARestartLoopBacksOffAndStartsOverOnceHealthy()
    {
        var tracker = new ContainerAlertTracker();
        var now = Start;
        int Loop()
        {
            tracker.Ingest([Box("a", "running", "Up 1 s")], now);
            now = now.AddSeconds(10);
            var alerts = tracker.Ingest([Box("a", "restarting", "Restarting (1) 1 second ago")], now);
            now = now.AddSeconds(10);
            return alerts.Count(alert => alert.Kind == ContainerAlertKind.Restarting);
        }
        tracker.Ingest([], now);
        Assert.AreEqual(1, Loop(), "at once");
        Assert.AreEqual(0, Loop(), "not again within 5 min");
        Assert.IsTrue(tracker.IsTroubled("a", now.AddSeconds(-10)));
        now = Start.AddMinutes(6);
        Assert.AreEqual(1, Loop(), "after 5 min");
        now = now.AddMinutes(10);
        Assert.AreEqual(0, Loop(), "then 15 min");
        now = now.AddMinutes(6);
        Assert.AreEqual(1, Loop());
        now = now.AddMinutes(30);
        Assert.AreEqual(0, Loop(), "then every hour");
        now = now.AddMinutes(31);
        Assert.AreEqual(1, Loop());
        // Healthy for 10 minutes: a fresh start.
        tracker.Ingest([Box("a", "running", "Up")], now);
        now = now.AddMinutes(11);
        tracker.Ingest([Box("a", "running", "Up")], now);
        Assert.AreEqual(1, Loop(), "at once again");
    }

    [TestMethod]
    public void AnAcknowledgedContainerIsQuietUntilItRecovers()
    {
        var tracker = new ContainerAlertTracker();
        tracker.Ingest([Box("a", "running", "Up (healthy)")], Start);
        var alerts = tracker.Ingest([Box("a", "running", "Up (unhealthy)")], Start.AddSeconds(5));
        Assert.AreEqual(ContainerAlertKind.Unhealthy, alerts.Single().Kind);
        Assert.IsTrue(tracker.CanAcknowledge(Box("a", "running", "Up (unhealthy)"), Start.AddSeconds(5)));
        tracker.Acknowledge("a");
        Assert.IsFalse(tracker.NeedsAttention(Box("a", "running", "Up (unhealthy)"), Start.AddSeconds(6)));
        tracker.Ingest([Box("a", "running", "Up (healthy)")], Start.AddMinutes(10));
        Assert.AreEqual(0, tracker.Ingest([Box("a", "running", "Up (unhealthy)")], Start.AddMinutes(11)).Count, "still acknowledged");
        tracker.Ingest([Box("a", "running", "Up (healthy)")], Start.AddMinutes(12));
        tracker.Ingest([Box("a", "running", "Up (healthy)")], Start.AddMinutes(23));
        Assert.IsFalse(tracker.Acknowledged.Contains("a"), "healthy 10 minutes");
        Assert.AreEqual(1, tracker.Ingest([Box("a", "running", "Up (unhealthy)")], Start.AddMinutes(24)).Count);
        // Docker went away: nothing that changed meanwhile is news.
        tracker.Reset();
        Assert.AreEqual(0, tracker.Ingest([Box("a", "exited", "Exited (1)")], Start.AddMinutes(30)).Count);
        Assert.AreEqual(0, tracker.Ingest([Box("a", "exited", "Exited (1)")], Start.AddMinutes(31)).Count);
    }

    [TestMethod]
    public void TheToastsSayWhy()
    {
        var exited = new ContainerAlert(ContainerAlertKind.Exited, "a", "api", 137);
        var oom = ContainerToasts.One(exited, new ContainerExit(true, 137, 0));
        Assert.AreEqual(("api stopped", "137", "Out of memory (reported by Docker)", ToastKind.Failed, "Containers"), (oom.Title, oom.Side, oom.Detail, oom.Kind, oom.Section));
        Assert.AreEqual("Exited with code 137", ContainerToasts.One(exited, null).Detail, "without Docker's answer, the code alone");
        Assert.AreEqual(ToastKind.Info, ContainerToasts.One(exited with { ExitCode = 0 }, null).Kind);
        var loop = ContainerToasts.One(new ContainerAlert(ContainerAlertKind.Restarting, "a", "api", 1), new ContainerExit(false, 1, 4));
        Assert.AreEqual(("api restarted 4 times", "1", "Last exit 1: the app crashed"), (loop.Title, loop.Side, loop.Detail));
        Assert.AreEqual("api is restarting", ContainerToasts.One(new ContainerAlert(ContainerAlertKind.Restarting, "a", "api", 1), new ContainerExit(false, 1, 2)).Title);
        Assert.AreEqual(ToastKind.Warning, ContainerToasts.One(new ContainerAlert(ContainerAlertKind.Unhealthy, "a", "db"), null).Kind);
        var many = ContainerToasts.For([exited, exited with { Id = "b", Name = "db", ExitCode = 0 }, exited with { Id = "c", Name = "web", ExitCode = 143 }], new Dictionary<string, ContainerExit>());
        Assert.AreEqual(1, many.Count);
        Assert.AreEqual(("3 containers stopped", "api exited (137), db exited (0), web exited (143)", ToastKind.Failed), (many[0].Toast.Title, many[0].Toast.Detail, many[0].Toast.Kind));
        CollectionAssert.AreEqual((string[])["a", "b", "c"], many[0].Ids);
        Assert.AreEqual(2, ContainerToasts.For([exited, exited with { Id = "b" }], new Dictionary<string, ContainerExit>()).Count);
    }

    [TestMethod]
    public void TheAppBehindTheEngine()
    {
        string[] docker = [@"C:\Program Files\Docker\Docker\Docker Desktop.exe"], podman = [@"C:\Users\me\AppData\Local\Programs\podman-desktop\Podman Desktop.exe"];
        Assert.AreEqual("Docker Desktop", DockerApp.Behind("dockerDesktopLinuxEngine", _ => true, docker, podman)?.Name);
        Assert.AreEqual(podman[0], DockerApp.Behind("podman-machine-default", _ => true, docker, podman)?.Program);
        Assert.IsNull(DockerApp.Behind("docker_engine", _ => false, docker, podman), "plain Docker Engine has no app");
        Assert.IsNull(DockerApp.Behind(null, _ => true, docker, podman));
    }
}
