# The app updates itself, with nobody at the PC: test builds of three versions, and a local
# folder in place of GitHub. Made for GitHub's Windows machines.
#   ./windows/tests/ui/update.ps1 -Arch x64 -Out <folder for screenshots>
param([string]$Arch, [string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class F {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr w, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr w, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int how);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
  // On the Windows 11 machine, GitHub's own setup starts WSL every half minute, whose offer
  // to update takes the keyboard (as in drive.ps1). Its window is hidden as it comes, and
  // who had the keyboard has it again.
  public static void HideTerminals() {
    var thread = new System.Threading.Thread(() => {
      IntPtr last = IntPtr.Zero; var kind = new StringBuilder(200);
      for (;; System.Threading.Thread.Sleep(20)) {
        var front = GetForegroundWindow(); kind.Clear(); GetClassName(front, kind, 200);
        if (kind.ToString() != "CASCADIA_HOSTING_WINDOW_CLASS") { if (front != IntPtr.Zero) last = front; continue; }
        ShowWindow(front, 0); SetForegroundWindow(last);
      }
    });
    thread.IsBackground = true; thread.Start();
  }
}
'@
$work = Join-Path ([IO.Path]::GetTempPath()) 'lcc-update'; Remove-Item $work -Recurse -Force -ErrorAction Ignore
$app = "$work\app\LocalhostControlCenter.exe"; $data = "$work\data"; $feed = "$work\feed"
$null = New-Item -ItemType Directory -Force "$work\app", $feed, $Out
$failed = 0
function Check($name, $ok, $detail = '') { if (-not $ok) { $script:failed++ }; Write-Host ("{0}  {1}  {2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $name, $detail) }
function Until($seconds, $what) { $end = (Get-Date).AddSeconds($seconds); while ((Get-Date) -lt $end) { if (& $what) { return $true }; Start-Sleep -m 300 }; [bool](& $what) }
function Version { [Diagnostics.FileVersionInfo]::GetVersionInfo($app).FileVersion -replace '\.0$', '' }
function Running { @(Get-Process LocalhostControlCenter -ErrorAction Ignore | Where-Object { $_.Path -eq $app }) }
function Front { $s = New-Object Text.StringBuilder 200; [void][F]::GetWindowText([F]::GetForegroundWindow(), $s, 200); $s.ToString() }
function Shot($name) { $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object Drawing.Bitmap $b.Width, $b.Height; $g = [Drawing.Graphics]::FromImage($i); $g.CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save("$Out\update-$name.png"); $g.Dispose(); $i.Dispose() }
function Build($name, $version, $test) { & "$PSScriptRoot\..\..\build.ps1" -Arch $Arch -Out "$work\$name" -More "-p:Version=$version", "-p:UpdateTest=$test" | Out-Null }
function Release($name) {
  Remove-Item "$feed\*" -ErrorAction Ignore
  $zip = "$feed\LocalhostControlCenter-0.0.2-windows-$Arch.zip"; Compress-Archive "$work\$name\LocalhostControlCenter.exe" $zip
  $sum = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  Set-Content "$feed\releases.json" "[{`"tag_name`":`"windows-v0.0.2`",`"draft`":false,`"assets`":[{`"name`":`"$(Split-Path $zip -Leaf)`",`"digest`":`"sha256:$sum`"}]}]"
}
# Version 0.0.1, as someone has it.
function Start_($settings = '{}') {
  Running | Stop-Process -Force; Start-Sleep 1; Remove-Item $data, "$work\app\*" -Recurse -Force -ErrorAction Ignore
  $null = New-Item -ItemType Directory $data; Set-Content "$data\settings.json" $settings
  Copy-Item "$work\one\LocalhostControlCenter.exe" $app; $script:first = Start-Process $app '--data', $data -PassThru
}
$env:LCC_UPDATE_FEED = $feed
Build 'one' '0.0.1' 'yes'; Build 'two' '0.0.2' 'yes'; Build 'broken' '0.0.2' 'broken'; Build 'hangs' '0.0.2' 'hangs'
[F]::HideTerminals()
$notepad = Start-Process notepad -PassThru; Until 15 { (Front) -match 'Notepad' } | Out-Null; $before = Front

Release 'two'; Start_
Check 'a new version is installed with no click' (Until 90 { (Version) -eq '0.0.2' -and $first.HasExited -and (Running).Count -eq 1 }) (Version)
Check 'the program in front stayed there' ((Front) -eq $before) "'$before' -> '$(Front)'"
$second = Running; Shot 'done'
Check 'nothing is left of the update' (Until 40 { @(Get-ChildItem "$work\app").Count -eq 1 }) "$((Get-ChildItem "$work\app").Name)"
Start-Sleep 12; Check 'and it does not start over' ((Running).Count -eq 1 -and (Running)[0].Id -eq $second[0].Id)

Start_ '{ "UpdatesItself": false }'; Start-Sleep 15
Check 'turned off, nothing is installed' ((Version) -eq '0.0.1' -and -not $first.HasExited) (Version)

foreach ($kind in 'broken', 'hangs') {
  Release $kind; Start_
  Check "one that $(if ($kind -eq 'broken') { 'does not start' } else { 'hangs' }) is noticed" (Until 120 { (Get-Content "$data\settings.json" -Raw) -match '"SkippedVersion": "0.0.2"' }) (Get-Content "$data\settings.json" -Raw)
  Check 'the version before it goes on' (Until 10 { (Version) -eq '0.0.1' -and -not $first.HasExited -and (Running).Count -eq 1 }) (Version)
  Start-Sleep 15; Shot "back-from-$kind"
  Check 'and it is not tried again' ((Version) -eq '0.0.1' -and -not $first.HasExited -and (Running).Count -eq 1) (Version)
}
if (Test-Path "$data\errors.txt") { $failed++; Get-Content "$data\errors.txt" }

Running | Stop-Process -Force; Stop-Process -Id $notepad.Id -ErrorAction Ignore
Write-Host "$failed failed"; exit [int]($failed -gt 0)
