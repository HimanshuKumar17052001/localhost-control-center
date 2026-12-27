using System.Text;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// A new terminal window, for what the run box can't do.
[TestClass]
public class TerminalTests
{
    const string Shell = @"C:\Program Files\PowerShell\7\pwsh.exe";

    static string Decode(string base64) => Encoding.Unicode.GetString(Convert.FromBase64String(base64));

    [TestMethod]
    public void TheCommandGoesInEncodedAndIsCheckedThere()
    {
        var command = "echo 'it''s’'; npm run dev";
        var (program, arguments) = Terminal.For(command, @"C:\code\a;b", Shell, true, @"C:\lcc\guard");
        Assert.AreEqual("wt.exe", program);
        CollectionAssert.AreEqual((string[])["-w", "new", "-d", @"C:\code\a\;b", Shell, "-NoLogo", "-NoExit", "-EncodedCommand"], arguments.Take(8).ToList(), "a ; in the folder is not Windows Terminal's");
        var script = Decode(arguments[8]);
        // The command and the guard's folder are in it only encoded: no quote can end a string.
        Assert.IsFalse(script.Contains("npm run dev"), "the command is not in the script as text");
        StringAssert.Contains(script, $"FromBase64String('{Terminal.Encode(command)}')");
        StringAssert.Contains(script, $"FromBase64String('{Terminal.Encode(@"C:\lcc\guard")}')");
        // As in the run box: read with the profile's aliases, then run with the stand-ins,
        // line after line, and the shell left as it was.
        StringAssert.Contains(script, RunScript.Check);
        StringAssert.Contains(script, RunScript.Guard);
        StringAssert.Contains(script, "Not run: this may change a cluster.");
        StringAssert.Contains(script, "Stopped: that line failed");
        StringAssert.Contains(script, "$ExecutionContext.InvokeCommand.PostCommandLookupAction = $lcc.lookup");
        Assert.IsTrue(script.IndexOf(RunScript.Check, StringComparison.Ordinal) < script.IndexOf(RunScript.Guard, StringComparison.Ordinal));
    }

    [TestMethod]
    public void ALongCommandComesInAFile()
    {
        var script = Terminal.Script("npm run dev", @"C:\lcc\guard", @"C:\lcc\run\command-1.txt");
        Assert.IsFalse(script.Contains(Terminal.Encode("npm run dev")));
        StringAssert.Contains(script, @"[IO.File]::ReadAllText('C:\lcc\run\command-1.txt', [Text.Encoding]::UTF8)");
        StringAssert.Contains(script, @"Remove-Item -LiteralPath 'C:\lcc\run\command-1.txt'");
        var folder = Directory.CreateTempSubdirectory("lcc run ").FullName;
        try
        {
            var path = Terminal.WriteCommand("é ‘x’", folder);
            Assert.AreEqual("é ‘x’", File.ReadAllText(path));
            File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddHours(-2));
            var next = Terminal.WriteCommand("y", folder);
            Assert.IsFalse(File.Exists(path), "one that waited an hour is cleared");
            Assert.IsTrue(File.Exists(next));
        }
        finally { Directory.Delete(folder, true); }
    }

    [TestMethod]
    public void WithoutWindowsTerminalAPowerShellWindow()
    {
        var (program, arguments) = Terminal.For(null, @"C:\code", Shell, false, @"C:\lcc\guard");
        Assert.AreEqual(Shell, program);
        CollectionAssert.AreEqual((string[])["-NoLogo"], arguments);
    }

    [TestMethod]
    public void AClusterChangeIsNeverOpened()
    {
        Assert.AreEqual("This may change a cluster. Copy it and check the context in your terminal first.", Terminal.Open("kubectl delete pod web-1", Folders.Home, "guard"));
    }

    [TestMethod]
    public void EveryQuotePowerShellKnowsIsDoubled()
    {
        Assert.AreEqual("'it''s'", PowerShellText.Quote("it's"));
        Assert.AreEqual("'D’’Angelo ‘‘x’’ ‚‚ ‛‛'", PowerShellText.Quote("D’Angelo ‘x’ ‚ ‛"));
        Assert.AreEqual("''", PowerShellText.Quote(""));
        Assert.AreEqual("& 'kubectl' 'port-forward' 'svc/it’’s' '8080:80'", Tunnels.PowerShellCommand("kubectl port-forward svc/it’s 8080:80"));
    }
}
