using System.Text;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Lcc.Tests;

/// A new terminal window, for what the run box can't do.
[TestClass]
public class TerminalTests
{
    const string Shell = @"C:\Program Files\PowerShell\7\pwsh.exe";

    [TestMethod]
    public void TheCommandGoesInEncodedAndIsShownFirst()
    {
        var (program, arguments) = Terminal.For("echo 'it''s'; npm run dev", @"C:\code\shop", Shell, true);
        Assert.AreEqual("wt.exe", program);
        CollectionAssert.AreEqual((string[])["-w", "new", "-d", @"C:\code\shop", Shell, "-NoLogo", "-NoExit", "-EncodedCommand"], arguments.Take(8).ToList());
        var script = Encoding.Unicode.GetString(Convert.FromBase64String(arguments[8]));
        Assert.AreEqual("Write-Host ('PS> ' + 'echo ''it''''s''; npm run dev') -ForegroundColor DarkGray\necho 'it''s'; npm run dev", script);
        // Windows Terminal reads a ; as the start of another tab: none can be in it.
        Assert.IsFalse(arguments[8].Contains(';'));
    }

    [TestMethod]
    public void WithoutWindowsTerminalAPowerShellWindow()
    {
        var (program, arguments) = Terminal.For(null, @"C:\code", Shell, false);
        Assert.AreEqual(Shell, program);
        CollectionAssert.AreEqual((string[])["-NoLogo"], arguments);
    }

    [TestMethod]
    public void AClusterChangeIsNeverOpened()
    {
        Assert.AreEqual("This may change a cluster. Copy it and check the context in your terminal first.", Terminal.Open("kubectl delete pod web-1", Folders.Home));
    }
}
