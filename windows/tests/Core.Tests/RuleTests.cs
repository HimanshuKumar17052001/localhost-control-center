using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

[TestClass]
public class ClusterRuleTests
{
    [TestMethod]
    public void ReadsAreFine()
    {
        foreach (var text in (string[])["kubectl get pods -n a", "kubectl.exe logs x", "kubectl rollout status deploy/x", "kubectl auth can-i delete pods", "helm list", "helm template .", "kubectl --context prod get pods",
            "tsh login", "tsh kubectl get pods", "minikube start", "wsl kubectl get pods", "git commit -m \"kubectl delete\"", "echo kubectl delete pod x", "npm test", "kubectl", "",
            "wsl ~ kubectl logs x", "docker run --rm -t app", "docker build -t app .", "docker exec kind kubectl get pods", "minikube status", "wsl bash -c \"for p in a b; do kubectl get pod $p; done\"",
            "wsl grep -rn kubectl .", "wsl which kubectl helm", "wsl sudo apt install kubectl helm", "cmd /c findstr kubectl README.md", @"cmd /c C:\tools\kubectl.exe get pods", "minikube -p delete status", "az aks command invoke -g a -n b --command \"kubectl get pods\""])
            Assert.IsFalse(ClusterRule.TextChanges(text), text);
    }

    [TestMethod]
    public void ChangesAreFoundHoweverTheyAreWritten()
    {
        foreach (var text in (string[])["kubectl delete pod x", "KUBECTL.EXE delete pod x", @"C:\tools\kubectl.exe apply -f a.yaml", "kubectl -n prod scale deploy/x --replicas=0", "kubectl rollout restart deploy/x", "helm upgrade api .",
            "tsh kubectl delete pod x", "wsl -d Ubuntu kubectl delete pod x", "wsl -- bash -c \"kubectl delete pod x\"", "cmd /c kubectl delete pod x", "cmd /c \"cd x && kubectl delete pod x\"", "powershell -NoProfile -Command \"kubectl delete pod x\"",
            "git pull; kubectl apply -f .", "kubectl get pods | % { kubectl delete $_ }", "if ($true) { kubectl delete pod x }", "& kubectl delete pod x", "& 'kubectl' delete pod x", "sudo kubectl delete pod x", "minikube kubectl -- delete pod x",
            "# don't do this twice\nkubectl delete pod x", "kubectl `\n  delete pod x", "oc delete pod x", "start /b kubectl delete pod x", "x=$(kubectl delete pod x)",
            "wsl ~ kubectl delete pod x", "wsl bash -c \"for p in a b; do kubectl delete pod $p; done\"", "wsl bash -c 'if true; then kubectl delete pod x; fi'", "wsl timeout 60 kubectl delete pod x", "wsl xargs -a pods.txt kubectl delete pod",
            "wsl bash -c \"bash -c 'kubectl delete pod x'\"", "docker exec kind-control-plane kubectl delete pod x", "docker compose exec tools helm upgrade api .", "tsh ssh node kubectl delete pod x", "minikube ssh kubectl delete pod x", "minikube delete",
            "cmd /c \"if exist x kubectl delete pod x\"",
            @"cmd /c C:\tools\kubectl.exe delete pod x", @"powershell -Command ""& C:\tools\kubectl.exe delete pod x""", @"cmd /c .\kubectl.exe delete pod x", "wsl bash -c \"kubectl \\\n delete pod x\"", "minikube -p staging delete",
            "az aks command invoke -g a -n b --command \"kubectl delete pod x\"", "wsl grep -q x a.txt && kubectl delete pod x", "wsl bash -c \"grep $(kubectl delete pod x) y\"", "wsl k\\ubectl delete pod x"])
            Assert.IsTrue(ClusterRule.TextChanges(text), text);
    }
}

[TestClass]
public class TextTests
{
    static string Read(params string[] parts)
    {
        var output = new OutputText();
        foreach (var part in parts) output.Append(part);
        return output.Text;
    }

    [TestMethod]
    public void OutputIsPlainText()
    {
        Assert.AreEqual("ok done", Read("\x1b[1;32mok\x1b[0m done\r\n"));
        Assert.AreEqual("a\nlink", Read("\x1b]0;title\aa\n\x1b]8;;http://x\x1b\\link\n"));
        Assert.AreEqual("100%\nnext", Read("10%\r50%\r100%\nnext"));
        Assert.AreEqual("red", Read("\x1b[3", "1mred\x1b", "[0m"));
        var output = new OutputText();
        for (int i = 1; i <= 1000; i++) output.Append($"line {i}\n");
        Assert.AreEqual(600, output.Dropped);
        Assert.AreEqual("line 999\nline 1000", output.Tail(2));
    }

    [TestMethod]
    public void AFolderForWhatIsTyped()
    {
        string home = @"C:\Users\me", here = @"C:\Users\me\code";
        Assert.AreEqual(@"C:\Users\me\code\shop", Folders.Resolve("shop", here, home));
        Assert.AreEqual(@"C:\Users\me", Folders.Resolve("..", here, home));
        Assert.AreEqual(@"C:\Users\me\a b", Folders.Resolve("\"~/a b\"", here, home));
        Assert.AreEqual(@"D:\", Folders.Resolve("D:", here, home));
        Assert.AreEqual(@"C:\", Folders.Resolve(@"..\..\..\..\..", here, home));
        Assert.AreEqual(@"~\code", Folders.Short(here, home));
        Assert.AreEqual(@"C:\Users\mei", Folders.Short(@"C:\Users\mei", home));
        Assert.AreEqual("~", Folders.DestinationOfCd("cd"));
        Assert.AreEqual("My Docs", Folders.DestinationOfCd("cd 'My Docs'"));
        Assert.AreEqual(@"..\api", Folders.DestinationOfCd(@"Set-Location ..\api"));
        foreach (var text in (string[])["cd $HOME", "cd -", "cd a; ls", "cd a b", "cd sh*", "cdx", "ls"]) Assert.IsNull(Folders.DestinationOfCd(text), text);
        CollectionAssert.AreEqual((string[])["Shop", "workshop"], Folders.Matching("sh", ["api", "workshop", "Shop"]));
    }

    [TestMethod]
    public void WhatAPastedBlockBecomes()
    {
        Assert.AreEqual("npm i\nnpm test", RunBox.Clean("# install\r\n$ npm i\r\n$ npm test\r\n"));
        Assert.AreEqual("git commit -m \"a\n\n#42 b\"", RunBox.Clean("git commit -m \"a\n\n#42 b\""));
        Assert.AreEqual(2, RunBox.LineCount("a\n# b\n\nc"));
        Assert.IsNull(RunBox.TooLong(string.Join("\r\n", Enumerable.Repeat("echo a", 200))));
        Assert.AreEqual("That is 400 lines, and this box takes up to 200. Save it as a file and run that instead.", RunBox.TooLong(new string('\n', 399)));
        Assert.IsNull(RunBox.TooLong(new string('a', 16_000)));
        Assert.IsNotNull(RunBox.TooLong(new string('a', 16_001)));
        Assert.AreEqual("vim", RunBox.Interactive("vim a.txt"));
        Assert.AreEqual("python", RunBox.Interactive("python"));
        Assert.IsNull(RunBox.Interactive("python app.py"));
        Assert.AreEqual("An interactive docker", RunBox.Interactive("docker exec -it db bash"));
        Assert.IsNull(RunBox.Interactive("docker build -t app ."));
        Assert.IsNull(RunBox.Interactive("docker logs -t db"));
    }

    [TestMethod]
    public void ContainersAreReadFromDockersAnswer()
    {
        var list = Docker.Parse("""
            [{"Id":"aaaaaaaaaaaaaaaa","Names":["/worker"],"Image":"shop/worker","State":"exited","Status":"Exited (1) 2 minutes ago","Ports":[]},
             {"Id":"bbbbbbbbbbbbbbbb","Names":["/db"],"Image":"postgres:16","State":"running","Status":"Up 2 hours","Ports":[{"PrivatePort":5432,"PublicPort":5432,"Type":"tcp"},{"IP":"::","PrivatePort":5432,"PublicPort":5432,"Type":"tcp"},{"PrivatePort":80,"Type":"tcp"}]},
             {"Id":"cccccccccccccccc","Names":["/old"],"Image":"x","State":"exited","Status":"Exited (0) 2 days ago"}]
            """);
        CollectionAssert.AreEqual((string[])["db", "worker", "old"], list.Select(item => item.Name).ToArray());
        CollectionAssert.AreEqual((int[])[5432], list[0].Ports);
        CollectionAssert.AreEqual((bool[])[false, true, false], list.Select(item => item.NeedsAttention).ToArray());
    }
}

[TestClass]
public class DockLayoutTests
{
    static readonly Edge[] Edges = Enum.GetValues<Edge>();

    [TestMethod]
    public void EverythingStaysOnTheScreen()
    {
        foreach (var area in (Box[])[new(0, 0, 1024, 720), new(0, 0, 2560, 1392), new(-1920, 100, 1920, 1032), new(48, 0, 1232, 800), new(0, 0, 1366, 560)])
            foreach (var edge in Edges)
                for (int step = 0; step <= 20; step++)
                {
                    var layout = new DockLayout(new Place(edge, step / 20.0), area);
                    Box OnScreen(Box box) => box with { X = box.X + layout.Window.X, Y = box.Y + layout.Window.Y };
                    foreach (double height in (double[])[60, 200, 400, 2000])
                    {
                        var panel = layout.Panel(height);
                        Assert.IsTrue(area.Contains(OnScreen(panel)), $"{edge} {step} {height}: {OnScreen(panel)} is off {area}");
                        Assert.IsTrue(new Box(0, 0, DockLayout.WindowWidth, DockLayout.WindowHeight).Contains(panel), $"{edge} {step}: {panel} is cut");
                        Assert.IsTrue(panel.Contains(layout.Pill), $"{edge} {step} {height}: {panel} misses {layout.Pill}");
                    }
                }
        var home = new DockLayout(Place.Home, new Box(0, 0, 1920, 1032));
        Assert.AreEqual(0, home.Pill.Y + home.Window.Y, "flush with the top");
        Assert.AreEqual(960, home.Pill.MidX + home.Window.X, "in the middle");
    }

    [TestMethod]
    public void ItLandsAtTheNearestEdge()
    {
        var display = new Display("main", new Box(0, 0, 1920, 1032), true);
        Edge At(double x, double y) => DockLayout.Landing(x, y, display).Edge;
        Assert.AreEqual(Edge.Home, At(960, 5));
        Assert.AreEqual(Edge.Home, At(1100, 100));
        Assert.AreEqual(Edge.Left, At(40, 500));
        Assert.AreEqual(Edge.Right, At(1900, 500));
        Assert.AreEqual(Edge.Bottom, At(900, 1070));
        Assert.AreEqual(Edge.Top, At(300, 20));
        Assert.AreEqual(Edge.Top, DockLayout.Landing(960, 5, display with { IsPrimary = false }).Edge, "home is on the main display");
        var place = DockLayout.Landing(1900, 400, display);
        var layout = new DockLayout(place, display.Area);
        Assert.AreEqual(400, layout.Pill.MidY + layout.Window.Y, 0.01, "under the pointer");
    }
}

[TestClass]
public class SettingsTests
{
    [TestMethod]
    public void WhatIsChosenComesBackAndABrokenFileIsKept()
    {
        var folder = Directory.CreateTempSubdirectory("lcc").FullName;
        try
        {
            var settings = new Settings(folder);
            settings.Value.Place = new Place(Edge.Right, 0.4, "x");
            settings.Value.Bookmarks.Add(new Bookmark("npm test", @"C:\code"));
            settings.Save();
            var again = new Settings(folder);
            Assert.AreEqual(new Place(Edge.Right, 0.4, "x"), again.Value.Place);
            Assert.IsTrue(again.IsBookmarked("npm test", @"c:\CODE"));
            File.WriteAllText(Path.Combine(folder, "settings.json"), "{ nonsense");
            Assert.AreEqual(Place.Home, new Settings(folder).Value.Place);
            Assert.IsTrue(File.Exists(Path.Combine(folder, "settings.json.unreadable")));
        }
        finally { Directory.Delete(folder, true); }
    }
}
