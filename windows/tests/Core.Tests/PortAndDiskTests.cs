using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// Ports as rows, tunnels, port names, why a port was taken, and the disk.
[TestClass]
public class PortAndDiskTests
{
    static readonly DateTime Now = new(2026, 12, 27, 12, 0, 0, DateTimeKind.Utc);

    static Listener Port(int port, int pid, string program, string? line = null, Owner owner = Owner.Mine, bool loopback = false, DateTime? started = null) =>
        new(port, pid, program, false, owner, started ?? Now.AddHours(-1), line, loopback);

    [TestMethod]
    public void AProgramWithSeveralPortsIsOneRow()
    {
        var items = PortListing.Items([Port(9229, 7, "node", loopback: true), Port(3000, 7, "node"), Port(50123, 9, "Code"), Port(8000, 8, "python"), Port(3001, 11, "Node")]);
        CollectionAssert.AreEqual((string[])["node", "python", "Code"], items.Select(item => item.Name).ToList(), "where the first port of each sorts; ephemeral ports last");
        Assert.AreEqual(":3000 :3001 :9229", items[0].PortsLabel, "loopback-only after the others, names in any case");
        Assert.IsTrue(items[0].IsGroup);
        Assert.IsFalse(items[1].IsGroup);
        Assert.AreEqual(("45 s", "12 min", "1 hour", "3 hours", "1 day", "2 days"), (PortListing.Age(TimeSpan.FromSeconds(45)), PortListing.Age(TimeSpan.FromMinutes(12)),
            PortListing.Age(TimeSpan.FromMinutes(61)), PortListing.Age(TimeSpan.FromHours(3.5)), PortListing.Age(TimeSpan.FromHours(30)), PortListing.Age(TimeSpan.FromDays(2.2))));
    }

    [TestMethod]
    public void ACommandLineAsTheProgramGetsIt()
    {
        CollectionAssert.AreEqual((string[])[@"C:\Program Files\kubectl\kubectl.exe", "port-forward", "svc/api", "8080:80"], Tunnels.Argv(@"""C:\Program Files\kubectl\kubectl.exe"" port-forward svc/api  8080:80"));
        CollectionAssert.AreEqual((string[])[@"a\\b", @"say ""hi""", @"C:\x\"], Tunnels.Argv(@"a\\b ""say \""hi\"""" ""C:\x\\"""));
        CollectionAssert.AreEqual((string[])["", "x"], Tunnels.Argv(@""""" x"));
    }

    [TestMethod]
    public void TunnelsAreFoundByTheirCommandLine()
    {
        var forward = Tunnels.Classify(@"""C:\tools\kubectl.exe"" --context=arn:aws:eks:eu-west-1:1:cluster/prod-eks -n shop port-forward svc/api 8080:80 9090")!;
        Assert.AreEqual((TunnelKind.PortForward, "svc/api", "shop", "arn:aws:eks:eu-west-1:1:cluster/prod-eks"), (forward.Kind, forward.Target, forward.Namespace, forward.Context));
        var ssh = Tunnels.Classify(@"C:\Windows\System32\OpenSSH\ssh.exe -NfL 5432:db.internal:5432 -i C:\Users\me\.ssh\id jump.example.com")!;
        Assert.AreEqual((TunnelKind.Ssh, "jump.example.com"), (ssh.Kind, ssh.Target));
        Assert.IsNull(Tunnels.Classify("ssh -D 1080 host"), "no -L, no tunnel");
        Assert.IsNull(Tunnels.Classify("kubectl get pods"));
        Assert.IsNull(Tunnels.Classify("node server.js --port 8080"));

        var found = Tunnels.Find([
            Port(8080, 40, "kubectl", @"C:\tools\kubectl.exe port-forward svc/api 8080:80 9090"), Port(9090, 40, "kubectl", @"C:\tools\kubectl.exe port-forward svc/api 8080:80 9090"),
            Port(5432, 41, "ssh", "ssh -L 5432:db:5432 host"), Port(3000, 42, "node", "node x"),
            Port(7000, 43, "kubectl", "kubectl port-forward pod/web 7000", Owner.Other),
        ]);
        Assert.AreEqual(2, found.Count, "only the user's own: Restart runs it as this user");
        Assert.AreEqual(("ssh -L", "host"), (found[0].KindLabel, found[0].Target), "by the first port");
        Assert.AreEqual(("svc/api", ":8080 :9090", "port-forward · :8080 :9090"), (found[1].Target, found[1].PortsLabel, found[1].Detail));
        Assert.AreEqual("prod-eks", forward.Detail.Split(" · ")[^1]);
    }

    [TestMethod]
    public void ATunnelIsStartedAgainWithEveryWordAsItWas()
    {
        Assert.AreEqual(@"& 'C:\Program Files\kubectl\kubectl.exe' 'port-forward' 'svc/it''s' '8080:80'", Tunnels.PowerShellCommand(@"""C:\Program Files\kubectl\kubectl.exe"" port-forward svc/it's 8080:80"));
        Assert.IsFalse(ClusterRule.TextChanges(Tunnels.PowerShellCommand(@"C:\tools\kubectl.exe port-forward svc/api 8080:80")), "a port-forward only reads");
        Assert.AreEqual("kubectl port-forward svc/api 8080:80", Tunnels.Key(Tunnels.Argv(@"""C:\Tools\KUBECTL.EXE"" port-forward svc/api 8080:80")));
        var keys = Tunnels.Keys("cd api; kubectl port-forward 'svc/api' 8080:80").ToList();
        CollectionAssert.AreEqual((string[])["cd api", "kubectl port-forward svc/api 8080:80"], keys, string.Join(" | ", keys));
    }

    [TestMethod]
    public void ATunnelThatEndsByItselfIsSaidOnce()
    {
        var watch = new TunnelWatch();
        var line = @"C:\tools\kubectl.exe port-forward svc/api 8080:80";
        var tunnel = Tunnels.Find([Port(8080, 40, "kubectl", line)]);
        Assert.AreEqual(0, watch.Update(tunnel, pid => @"C:\code\shop", [], Now).Count, "the first scan only notes what runs");
        var ended = watch.Update([], pid => null, [], Now.AddSeconds(3));
        Assert.AreEqual(1, ended.Count);
        Assert.AreEqual(@"C:\code\shop", watch.Stopped[0].Folder, "its folder, read while it ran");
        Assert.AreEqual(0, watch.Update([], pid => null, [], Now.AddSeconds(6)).Count, "once");
        Assert.AreEqual(0, watch.Update(Tunnels.Find([Port(8080, 52, "kubectl", line)]), pid => null, [], Now.AddSeconds(9)).Count);
        Assert.AreEqual(0, watch.Stopped.Count, "it runs again");

        watch.Explain(line, Now.AddSeconds(10));
        Assert.AreEqual(0, watch.Update([], pid => null, [], Now.AddSeconds(12)).Count, "the app stopped it");
        watch.Update(Tunnels.Find([Port(8080, 53, "kubectl", line)]), pid => null, [], Now.AddMinutes(5));
        Assert.AreEqual(0, watch.Update([], pid => null, ["kubectl port-forward svc/api 8080:80"], Now.AddMinutes(6)).Count, "the run box says when its own ends");
        watch.Update(Tunnels.Find([Port(8080, 54, "kubectl", line)]), pid => null, [], Now.AddMinutes(7));
        watch.Update([], pid => null, [], Now.AddMinutes(9));
        Assert.IsTrue(watch.Dismiss(watch.Stopped[0]));
        Assert.AreEqual(0, watch.Stopped.Count);
    }

    static string? Files(string name, Dictionary<string, string> files) => files.GetValueOrDefault(name.Replace('\\', '/'));

    static List<int> Hinted(string command, Dictionary<string, string>? files = null) => PortHints.For(command, name => Files(name, files ?? [])).Select(hint => hint.Port).ToList();

    [TestMethod]
    public void ThePortsACommandNames()
    {
        CollectionAssert.AreEqual((int[])[3001], Hinted("node server.js --port 3001"));
        CollectionAssert.AreEqual((int[])[3002], Hinted("node server.js --port=3002"));
        CollectionAssert.AreEqual((int[])[4000], Hinted("$env:PORT=4000; node server.js"));
        CollectionAssert.AreEqual((int[])[4001], Hinted("$env:PORT = '4001'\nnpm.cmd run x"), "a script that can't be read: the variable");
        CollectionAssert.AreEqual((int[])[4002], Hinted("set PORT=4002 && node app.js"));
        CollectionAssert.AreEqual((int[])[4003], Hinted("PORT=4003 node app.js | tee log"));
        CollectionAssert.AreEqual((int[])[4004], Hinted("npx cross-env PORT=4004 node app.js"), "npx runs cross-env");
        CollectionAssert.AreEqual((int[])[8080], Hinted("docker run --rm -p 127.0.0.1:8080:80/tcp -p 53 nginx"));
        CollectionAssert.AreEqual((int[])[8081, 9091], Hinted("kubectl -n shop port-forward svc/api 8081:80 9091 :443"));
        CollectionAssert.AreEqual((int[])[8001], Hinted(@"py manage.py runserver 0.0.0.0:8001"));
        CollectionAssert.AreEqual((int[])[8002], Hinted("python -m http.server 8002 --bind 127.0.0.1"));
        CollectionAssert.AreEqual((int[])[8003], Hinted(@"& C:\php\php.exe -S localhost:8003"));
        CollectionAssert.AreEqual((int[])[8004], Hinted("cmd /c node app.js -p 8004"));
    }

    [TestMethod]
    public void TheUsualPortOfADevServer()
    {
        var next = PortHints.For("npx next dev")[0];
        Assert.AreEqual((3000, "Next.js", false), (next.Port, next.Framework, next.IsNamed));
        CollectionAssert.AreEqual((int[])[5000], Hinted("flask run"));
        CollectionAssert.AreEqual((int[])[8000], Hinted("uv run uvicorn app:main"));
        CollectionAssert.AreEqual((int[])[8000], Hinted(@"python .\manage.py runserver"));
        CollectionAssert.AreEqual((int[])[3000], Hinted("bundle exec rails s"));
        CollectionAssert.AreEqual((int[])[4200], Hinted("ng serve"));
        CollectionAssert.AreEqual((int[])[8080], Hinted(@".\mvnw.cmd spring-boot:run"));
        CollectionAssert.AreEqual((int[])[8000], Hinted("python -m http.server"));
    }

    [TestMethod]
    public void APackageScriptIsReadInItsFolder()
    {
        var files = new Dictionary<string, string>
        {
            ["package.json"] = """{ "scripts": { "dev": "next dev -p 3005", "serve": "npm run dev", "api": "PORT=4100 node api.js", "vite": "vite --strictPort" } }""",
            ["web/package.json"] = """{ "scripts": { "dev": "vite", "strict": "vite" } }""",
            ["web/vite.config.ts"] = "export default { server: { hmr: { port: 1234 }, port: 5180, strictPort: true } }",
        };
        CollectionAssert.AreEqual((int[])[3005], Hinted("npm run dev", files));
        CollectionAssert.AreEqual((int[])[3005], Hinted("npm run serve", files), "a script that runs another");
        CollectionAssert.AreEqual((int[])[4100], Hinted("pnpm api", files));
        CollectionAssert.AreEqual((int[])[3005, 3007], Hinted("npm run dev -- --port 3007", files), "with the flags after --");
        CollectionAssert.AreEqual((int[])[5173], Hinted("npm run vite", files), "a strict Vite, on its usual port");
        CollectionAssert.AreEqual((int[])[5180], Hinted("cd web; npm run dev", files), "the config of the folder it went to, not hmr's port");
        CollectionAssert.AreEqual((int[])[], Hinted("npm run missing", files));
        Assert.AreEqual(0, PortHints.Scripts("not json").Count);
    }

    [TestMethod]
    public void NoFalseAlarms()
    {
        CollectionAssert.AreEqual((int[])[], Hinted("vite"), "Vite moves to the next port by itself");
        CollectionAssert.AreEqual((int[])[], Hinted("npx astro dev --port 4321"));
        CollectionAssert.AreEqual((int[])[], Hinted("hugo server -p 1313"));
        CollectionAssert.AreEqual((int[])[], Hinted("serve -p 3000"));
        CollectionAssert.AreEqual((int[])[], Hinted("psql -h localhost -p 5432"), "a client connects to a port");
        CollectionAssert.AreEqual((int[])[], Hinted("redis-cli -p 6379 ping"));
        CollectionAssert.AreEqual((int[])[], Hinted("ssh -p 2222 host"));
        CollectionAssert.AreEqual((int[])[], Hinted("Test-NetConnection localhost -Port 3000"));
        CollectionAssert.AreEqual((int[])[], Hinted("go build ./..."));
        CollectionAssert.AreEqual((int[])[], Hinted("cd api"));
        CollectionAssert.AreEqual((int[])[], Hinted("npm test"));
    }

    [TestMethod]
    public void WhoHeldThePort()
    {
        var started = Now.AddSeconds(-2);
        var hints = PortHints.For("node server.js --port 3000");
        var old = Port(3000, 70, "python", "python -m http.server 3000", started: Now.AddDays(-2).ToLocalTime());
        var mine = Port(3000, 71, "node", "node server.js --port 3000", started: Now.AddSeconds(-1).ToLocalTime());
        Assert.AreEqual(70, PortClashes.Find(hints, [mine, old], started, 999)!.Holder.Pid);
        Assert.IsNull(PortClashes.Find(hints, [mine], started, 999), "one that started since is the command's own");
        Assert.IsNull(PortClashes.Find(hints, [old], started, 70), "never the app itself");
        Assert.IsNull(PortClashes.Find(PortHints.For("vite"), [old], started, 999));

        var toast = PortClashes.Toast(PortClashes.Find(hints, [old], started, 999)!, 1, Now);
        Assert.AreEqual(("Port 3000 is in use", "exit 1", "python, running 2 days", ToastKind.Failed, "Ports"), (toast.Title, toast.Side, toast.Detail, toast.Kind, toast.Section));
        var guess = PortClashes.Toast(PortClashes.Find(PortHints.For("flask run"), [Port(5000, 72, "python", started: Now.AddMinutes(-12).ToLocalTime())], started, 999)!, 2, Now);
        Assert.AreEqual(("Port 5000 may be why this failed", "Held by python, running 12 min"), (guess.Title, guess.Detail));
        var docker = PortClashes.Toast(PortClashes.Find(hints, [Port(3000, 73, "com.docker.backend", owner: Owner.Runtime, started: Now.AddDays(-1).ToLocalTime())], started, 999)!, 1, Now);
        Assert.AreEqual("Docker's port forwarder: a container has it", docker.Detail);
        var other = PortClashes.Toast(PortClashes.Find(hints, [new Listener(3000, 74, "nginx", true, Owner.Other, null, null)], started, 999)!, 1, Now);
        Assert.AreEqual("nginx, run by another user", other.Detail, "its start can't be read: it counts");
    }

    [TestMethod]
    public void PortNamesAndWhoHadAPort()
    {
        var folder = Directory.CreateTempSubdirectory("lcc ports ").FullName;
        try
        {
            var book = new PortBook(folder);
            Assert.IsTrue(book.SetName(3000, "  shop web "));
            Assert.IsFalse(book.SetName(3000, "shop web"), "the same");
            Assert.AreEqual("shop web", book.Name(3000));
            Assert.AreEqual(PortBook.MaxName, (book.SetName(4000, new string('x', 99)), book.Name(4000)!.Length).Item2);
            Assert.IsTrue(book.SetName(4000, ""));
            Assert.IsNull(book.Name(4000));

            var folders = new Dictionary<int, string?> { [7] = Path.Combine(folder, "shop") };
            Assert.IsTrue(book.Record([Port(3000, 7, "node", "node server.js --token=abcdef123456"), Port(135, 4, "svchost", owner: Owner.System)], folders, Now));
            Assert.IsFalse(book.Record([Port(3000, 7, "node", "node server.js --token=abcdef123456")], folders, Now.AddMinutes(1)), "only a later time");
            Assert.AreEqual("node server.js --token=•••", book.Value.Holders[3000].CommandLine, "no secrets kept");
            Assert.IsFalse(book.Value.Holders.ContainsKey(135), "Windows' own ports aren't noted");
            Assert.AreEqual(0, book.RecentlyFreed([3000], Now.AddMinutes(2)).Count, "it listens");
            var freed = book.RecentlyFreed([], Now.AddMinutes(2));
            Assert.AreEqual((3000, "shop"), (freed[0].Port, freed[0].Holder.Project));
            Assert.AreEqual(0, book.RecentlyFreed([], Now.AddDays(2)).Count, "a day at most");
            book.Save();

            var again = new PortBook(folder);
            Assert.AreEqual("shop web", again.Name(3000));
            Assert.AreEqual(Now.AddMinutes(1), again.Value.Holders[3000].LastSeen.ToUniversalTime());
            File.WriteAllText(Path.Combine(folder, "ports.json"), "{ not json");
            Assert.IsNull(new PortBook(folder).Name(3000));
            Assert.IsTrue(File.Exists(Path.Combine(folder, "ports.json.unreadable")), "kept aside, never overwritten unseen");
        }
        finally { Directory.Delete(folder, true); }
    }

    [TestMethod]
    public void TheDiskWarnsOncePerDip()
    {
        const long GB = 1L << 30;
        var space = new DiskSpace(476 * GB, (long)(476 * GB * 0.099));
        Assert.AreEqual(("9%", "47.1 GB", "476 GB", "940 MB"), (space.PercentLabel, DiskSpace.Bytes(space.Available), DiskSpace.Bytes(space.Total), DiskSpace.Bytes(940L << 20)));
        var watch = new DiskWatch();
        Assert.IsFalse(watch.Ingest(new DiskSpace(100, 20)));
        Assert.IsFalse(watch.Ingest(null));
        Assert.IsTrue(watch.Ingest(new DiskSpace(100, 9)), "the dip starts");
        Assert.IsFalse(watch.Ingest(new DiskSpace(100, 8)), "once");
        Assert.IsFalse(watch.Ingest(new DiskSpace(100, 12)));
        Assert.IsFalse(watch.Ingest(new DiskSpace(100, 9)), "about 10% it doesn't repeat");
        var noon = new DateTime(2026, 12, 27, 12, 0, 0);
        Assert.IsTrue(watch.Shows(noon));
        watch.HideForToday(noon);
        Assert.IsFalse(watch.Shows(noon.AddHours(11)));
        Assert.IsTrue(watch.Shows(noon.AddHours(12)), "after midnight");
        Assert.IsFalse(watch.Ingest(new DiskSpace(100, 16)));
        Assert.IsFalse(watch.Shows(noon), "over 15%: over");
        Assert.IsTrue(watch.Ingest(new DiskSpace(100, 5)), "the next dip");
        watch.SetWarns(false);
        Assert.IsFalse(watch.Shows(noon), "turned off");
        var trial = new DiskWatch(null, 0.99);
        Assert.IsTrue(trial.Ingest(new DiskSpace(100, 60)), "for a test, on a disk that isn't full");
        Assert.IsFalse(trial.Ingest(new DiskSpace(100, 99)), "once: it ends only over 100%");
    }

    [TestMethod]
    public void TheBigFolders()
    {
        var home = Path.Combine("C:", "Users", "me");
        var local = Path.Combine(home, "AppData", "Local");
        var shop = Path.Combine("C:", "code", "shop");
        var list = DiskScan.Candidates(home, local, [Path.Combine(shop, ".git"), Path.Combine(shop, ".git") + Path.DirectorySeparatorChar, Path.Combine("C:", "bare.git")]);
        Assert.AreEqual(Path.Combine(home, ".nuget", "packages"), list[0].Path);
        Assert.AreEqual(Path.Combine(local, "Docker", "wsl"), list.Single(item => item.Id == "docker").Path);
        var modules = list.Single(item => item.Id.StartsWith("node_modules:"));
        Assert.AreEqual(("node_modules in shop", Path.Combine(shop, "node_modules")), (modules.Title, modules.Path), "once per repository, and none for a bare one");

        var rows = DiskScan.Rows([new("a", "A", "a", 2L << 30), new("b", "B", "b", 1L << 29), new("c", "C", "c", 5L << 30), .. Enumerable.Range(0, 6).Select(i => new DiskFolder($"x{i}", "X", "x", (3L << 30) + i))]);
        Assert.AreEqual(5, rows.Count);
        Assert.AreEqual("c", rows[0].Id, "the largest first, none under 1 GB");
        Assert.AreEqual("5.0 GB", rows[0].SizeLabel);

        var folder = Directory.CreateTempSubdirectory("lcc disk ").FullName;
        try
        {
            Directory.CreateDirectory(Path.Combine(folder, "a", "b"));
            File.WriteAllBytes(Path.Combine(folder, "a", "one"), new byte[1000]);
            File.WriteAllBytes(Path.Combine(folder, "a", "b", "two"), new byte[500]);
            Assert.AreEqual(1500, DiskScan.Size(folder, () => false, TimeSpan.FromSeconds(10)));
            Assert.IsNull(DiskScan.Size(Path.Combine(folder, "gone"), () => false, TimeSpan.FromSeconds(10)));
            Assert.IsNull(DiskScan.Size(folder, () => false, TimeSpan.FromSeconds(10), maxEntries: 1), "too many");
            Assert.IsNull(DiskScan.Sizes([("a", "A", folder)], () => true, TimeSpan.FromSeconds(1)), "stopped");
            Assert.AreEqual(0, DiskScan.Sizes([("a", "A", folder)], () => false, TimeSpan.FromSeconds(1))!.Count, "under 1 GB");
        }
        finally { Directory.Delete(folder, true); }
    }
}
