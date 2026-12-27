using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

[TestClass]
public class ContextChangeTests
{
    [TestMethod]
    public void AwsSaysSoAtFiveMinutesAndAtTheEndOnce()
    {
        var alerts = new AwsAlerts();
        var start = new DateTime(2026, 12, 27, 10, 0, 0, DateTimeKind.Utc);
        var sso = new AwsStatus("shop-dev", AwsKind.Sso, start.AddMinutes(30), "111122223333");
        Assert.IsNull(alerts.Tick(sso, start));
        Assert.IsNull(alerts.Tick(sso, start.AddMinutes(20)), "10 minutes left");
        var soon = alerts.Tick(sso, start.AddMinutes(26))!;
        Assert.AreEqual(("AWS session: 4m left", ToastKind.Warning, "Context"), (soon.Title, soon.Kind, soon.Section));
        Assert.IsFalse(soon.Spoken.Contains("shop-dev") || soon.Spoken.Contains("1111"), "no names in a toast");
        Assert.IsNull(alerts.Tick(sso, start.AddMinutes(27)), "once");
        var ended = alerts.Tick(sso, start.AddMinutes(31))!;
        Assert.AreEqual(("AWS session expired", ToastKind.Failed), (ended.Title, ended.Kind));
        Assert.IsNull(alerts.Tick(sso, start.AddMinutes(40)));
        // Signed in again: a new expiry, said again.
        var renewed = sso with { Expires = start.AddMinutes(100) };
        Assert.IsNotNull(alerts.Tick(renewed, start.AddMinutes(96)));
    }

    [TestMethod]
    public void NothingForOldSessionsOrKeysThatLast()
    {
        var alerts = new AwsAlerts();
        var now = new DateTime(2026, 12, 27, 10, 0, 0, DateTimeKind.Utc);
        Assert.IsNull(alerts.Tick(new AwsStatus("old", AwsKind.Sso, now.AddHours(-3)), now), "expired before the app saw it");
        Assert.IsNull(alerts.Tick(new AwsStatus("keys", AwsKind.Keys), now));
        Assert.IsNull(alerts.Tick(null, now));
    }

    [TestMethod]
    public void KubectlOnlyFromFoldersInFull()
    {
        var folder = Directory.CreateTempSubdirectory("lcc kubectl ").FullName;
        try
        {
            var (bin, guard) = (Path.Combine(folder, "bin"), Path.Combine(folder, "guard"));
            Directory.CreateDirectory(bin);
            Directory.CreateDirectory(Path.Combine(guard, "kubectl"));
            File.WriteAllText(Path.Combine(bin, "kubectl.exe"), "");
            File.WriteAllText(Path.Combine(guard, "kubectl", "kubectl.exe"), "");
            Assert.AreEqual(Path.Combine(bin, "kubectl.exe"), KubeSwitch.FindKubectl($"{Path.Combine(guard, "kubectl")};bin;{bin}", guard), "not the stand-in, not a relative folder");
            Assert.IsNull(KubeSwitch.FindKubectl("bin", null));
        }
        finally { Directory.Delete(folder, true); }
    }
}
