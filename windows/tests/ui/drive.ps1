# Drives the real app on a real Windows desktop, with the mouse and the accessibility
# tree, and checks what it does. Made for GitHub's Windows machines: it closes windows.
#   ./windows/tests/ui/drive.ps1 -Exe <LocalhostControlCenter.exe> -Out <folder for screenshots>
param([string]$Exe, [string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class U {
  public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern void keybd_event(byte k, byte s, uint f, UIntPtr e);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr w, int x, int y, int width, int height, bool draw);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr w, StringBuilder s, int n);
  // On the Windows 11 machine, GitHub's own setup starts WSL every half minute, whose offer
  // to update takes the keyboard. Its window is hidden as it comes, and the program that had
  // the keyboard before has it again: never the app, which gives the keyboard back by
  // itself, and would keep it when handed it at the wrong moment.
  public static void HideTerminals() {
    var thread = new System.Threading.Thread(() => {
      IntPtr last = IntPtr.Zero; var kind = new StringBuilder(200); var title = new StringBuilder(200);
      for (;; System.Threading.Thread.Sleep(20)) {
        var front = GetForegroundWindow(); kind.Clear(); GetClassName(front, kind, 200);
        if (kind.ToString() != "CASCADIA_HOSTING_WINDOW_CLASS") {
          title.Clear(); GetWindowText(front, title, 200);
          if (front != IntPtr.Zero && title.ToString() != "Localhost Control Center") last = front;
          continue;
        }
        ShowWindow(front, 0); SetForegroundWindow(last); Console.WriteLine("  (hid a terminal)");
      }
    });
    thread.IsBackground = true; thread.Start();
  }
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int how);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool SystemParametersInfo(uint what, uint n, string s, uint how);
  [DllImport("user32.dll")] public static extern bool SetSysColors(int n, int[] which, int[] colors);
  // The rows with at least 20 pixels of the color in one stretch: an icon may have a few.
  public static int[] Find(int[] p, int w, int h, int color) {
    int l = w, t = h, r = -1, b = -1;
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
      int from = x; while (x < w && p[y * w + x] == color) x++;
      if (x - from < 20) continue;
      l = Math.Min(l, from); r = Math.Max(r, x - 1); t = Math.Min(t, y); b = Math.Max(b, y);
    }
    return new[] { l, t, r, b };
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr w, StringBuilder s, int n);
}
'@
New-Item -ItemType Directory -Force $Out | Out-Null
$failed = 0; $shots = 0
function Check($name, $ok, $detail = '') { if (-not $ok) { $script:failed++; Shot "failed-$name" }; Write-Host ("{0}  {1}  {2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $name, $detail) }
function Shot($name) { $script:shots++; $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object Drawing.Bitmap $b.Width, $b.Height; $g = [Drawing.Graphics]::FromImage($i); $g.CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save(("{0}\{1:00}-{2}.png" -f $Out, $script:shots, ($name -replace '[^\w-]', '-'))); $g.Dispose(); $i.Dispose() }
function Front { $s = New-Object Text.StringBuilder 200; [void][U]::GetWindowText([U]::GetForegroundWindow(), $s, 200); $s.ToString() }
function Until($seconds, $what) { $end = (Get-Date).AddSeconds($seconds); while ((Get-Date) -lt $end) { if (& $what) { return $true }; Start-Sleep -m 150 }; [bool](& $what) }

# The accessibility tree, as a screen reader sees it.
$uia = [Windows.Automation.AutomationElement]; $tree = [Windows.Automation.TreeScope]
function Window_ { $uia::RootElement.FindFirst($tree::Children, (New-Object Windows.Automation.AndCondition (New-Object Windows.Automation.PropertyCondition $uia::ProcessIdProperty, $app.Id), (New-Object Windows.Automation.PropertyCondition $uia::NameProperty, 'Localhost Control Center'))) }
# Nothing when the panel is being built again in the middle of it; the callers ask again.
function All($pattern) { try { $w = Window_; if ($w) { $w.FindAll($tree::Descendants, [Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.Name -match $pattern -and -not $_.Current.IsOffscreen } } } catch { } }
function One($pattern) { All $pattern | Select-Object -First 1 }
function Need($pattern) {
  $script:found = $null; if (Until 5 { $script:found = One $pattern; $script:found }) { return $script:found }
  Shot 'stopped'; $w = Window_; if ($w) { $w.FindAll($tree::Descendants, [Windows.Automation.Condition]::TrueCondition) | Where-Object { $_.Current.Name } | ForEach-Object { Write-Host "  sees: $($_.Current.ControlType.ProgrammaticName) '$($_.Current.Name)' offscreen=$($_.Current.IsOffscreen)" } }
  throw "no '$pattern'"
}
function Press($pattern) { (Need $pattern).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke(); Start-Sleep -m 350 }
function Type_($name, $text) { (Need "^$name`$").GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($text); Start-Sleep -m 250 }
# Asked again for a moment: the panel may be drawing that part again.
function Value($pattern) { $script:v = $null; Until 3 { $script:v = One $pattern; $script:v } | Out-Null; if ($v) { $v.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value } }
function Run_($text) { Type_ 'Command' $text; Press '^Run it$' }

# Where the shape is: the first pixels of its color, read off the screen.
function Shape_ {
  $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object Drawing.Bitmap $b.Width, $b.Height; $g = [Drawing.Graphics]::FromImage($i); $g.CopyFromScreen(0, 0, 0, 0, $i.Size); $g.Dispose()
  $d = $i.LockBits($b, 'ReadOnly', 'Format32bppArgb'); $p = New-Object int[] ($b.Width * $b.Height); [Runtime.InteropServices.Marshal]::Copy($d.Scan0, $p, 0, $p.Length); $i.UnlockBits($d); $i.Dispose()
  $l, $t, $r, $m = [U]::Find($p, $b.Width, $b.Height, -15461354)
  [pscustomobject]@{ L = $l; T = $t; R = $r; B = $m; W = $r - $l; H = $m - $t; X = [int](($l + $r) / 2); Y = [int](($t + $m) / 2) }
}
function To($x, $y) { [void][U]::SetCursorPos($x, $y); Start-Sleep -m 60 }
function Button($down) { [U]::mouse_event($(if ($down) { 2 } else { 4 }), 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -m 60 }
function Key($code) { [U]::keybd_event($code, 0, 0, [UIntPtr]::Zero); [U]::keybd_event($code, 0, 2, [UIntPtr]::Zero); Start-Sleep -m 150 }
function Away { To 500 600; Start-Sleep -m 900 }
function Drag($x, $y, $shot) {
  $s = Shape_; To $s.X $s.Y; Button $true
  1..25 | ForEach-Object { [void][U]::SetCursorPos([int]($s.X + ($x - $s.X) * $_ / 25), [int]($s.Y + ($y - $s.Y) * $_ / 25)); Start-Sleep -m 12; if ($shot -and $_ -eq 13) { Shot $shot } }
  Button $false; Start-Sleep -m 100; Away
}
function Click_($pattern, $times = 1) {
  $r = (Need $pattern).Current.BoundingRectangle; To ([int]($r.X + $r.Width / 2)) ([int]($r.Y + $r.Height / 2)); Start-Sleep -m 250
  for ($i = 0; $i -lt $times; $i++) { [U]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -m 25; [U]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -m 60 }; Start-Sleep -m 350
}
# Typed, as on a keyboard: only while the app has it, or it would go somewhere else.
function Keys { if ((Front) -ne 'Localhost Control Center') { Click_ '^Command$' }; if ((Front) -ne 'Localhost Control Center') { throw "the keyboard is with '$(Front)'" }; $args | ForEach-Object { [Windows.Forms.SendKeys]::SendWait($_); Start-Sleep -m 300 } }
function Small { $s = Shape_; $s.R -gt 0 -and $s.H -ge 1 -and $s.H -lt 100 }
# A click into Notepad, which has the keyboard then.
function Calm { Away; Button $true; Button $false; Start-Sleep -m 300 }
function Has($window) { Until 3 { (Front) -eq $window } }
function Close_ { Away; Until 3 { Small } | Out-Null }

$os = Get-CimInstance Win32_OperatingSystem; $area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea; $bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
Write-Host "$($os.Caption) build $($os.BuildNumber), $env:PROCESSOR_ARCHITECTURE, $($bounds.Width)x$($bounds.Height), work area $($area.Width)x$($area.Height)"
# A fresh Windows 11 shows its first-start screens and the Start menu over the desktop:
# closed, not answered.
Get-Process WWAHost, CloudExperienceHost*, UserOOBEBroker -ErrorAction Ignore | Stop-Process -Force -ErrorAction Ignore
Start-Sleep 2; (New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 1
for ($i = 0; $i -lt 5 -and (Front) -in 'Search', 'Start'; $i++) { Key 27; Start-Sleep 1 }

# A plain background: the widget is found by its color, which a picture may hold as well.
[void][U]::SystemParametersInfo(20, 0, '', 0); [void][U]::SetSysColors(1, @(1), @(0x806040))
$data = Join-Path $Out 'data'
trap { if (Test-Path "$data\errors.txt") { Write-Host '--- errors.txt'; Get-Content "$data\errors.txt" | Select-Object -First 25 | Write-Host }; Write-Host "app running: $(-not $app.HasExited)"; break }
$work = Join-Path $env:TEMP 'lcc work'; New-Item -ItemType Directory -Force (Join-Path $work 'api') | Out-Null
# Made-up context: a kubeconfig and AWS files of its own, which the variables name.
$fake = Join-Path $env:TEMP 'lcc context'; New-Item -ItemType Directory -Force $fake | Out-Null
"apiVersion: v1`ncontexts:`n- context:`n    cluster: shop-staging`n    namespace: payments`n  name: arn:aws:eks:eu-west-1:111122223333:cluster/shop-staging`n- context:`n    cluster: kind-dev`n  name: kind-dev`ncurrent-context: arn:aws:eks:eu-west-1:111122223333:cluster/shop-staging`nkind: Config`n" | Set-Content "$fake\kubeconfig"
"[profile shop-dev]`nregion = eu-west-1`n" | Set-Content "$fake\aws-config"
"[shop-dev]`naws_session_token = not-real`nx_security_token_expires = $((Get-Date).ToUniversalTime().AddMinutes(30).ToString('o'))`n" | Set-Content "$fake\aws-credentials"
$env:KUBECONFIG = "$fake\kubeconfig"; $env:AWS_CONFIG_FILE = "$fake\aws-config"; $env:AWS_SHARED_CREDENTIALS_FILE = "$fake\aws-credentials"; $env:AWS_PROFILE = 'shop-dev'
# A repository with a second worktree, and a stand-in for a coding agent.
$repo = Join-Path $work 'repo'; New-Item -ItemType Directory -Force $repo | Out-Null
function G { git -C $repo -c user.name=Test -c user.email=test@example.invalid -c init.defaultBranch=main -c commit.gpgsign=false @args 2>&1 | Out-Null }
G init -q; 'a' | Set-Content "$repo\a.txt"; G add a.txt; G commit -q -m first; G worktree add -q -b feat/login "$work\repo-login"; 'b' | Set-Content "$work\repo-login\b.txt"
New-Item -ItemType Directory -Force "$work\bin" | Out-Null; Copy-Item "$env:SystemRoot\System32\PING.EXE" "$work\bin\claude.exe"
$server = Start-Process python -ArgumentList '-m', 'http.server', 3000, '--bind', '127.0.0.1' -PassThru -WindowStyle Hidden
[U]::HideTerminals()
$notepad = Start-Process notepad -PassThru; Until 30 { $notepad.Refresh(); $notepad.MainWindowHandle -ne 0 } | Out-Null; Start-Sleep 2
[void][U]::MoveWindow($notepad.MainWindowHandle, 140, 200, 760, 470, $true)
To 500 600
function Launch { $script:app = Start-Process $Exe -ArgumentList '--data', "`"$data`"" -PassThru; Until 30 { Window_ } | Out-Null; Start-Sleep 3 }
$clock = [Diagnostics.Stopwatch]::StartNew(); Launch
Check 'it starts' ([bool](Window_)) "$([int]$clock.Elapsed.TotalSeconds) s"
# A new install opens the panel once, at its welcome.
Check 'a new install opens at its welcome' (Until 10 { (Shape_).H -gt 150 -and (One '^Close the welcome for good') }); Check 'with its steps' ([bool](One '^Start with Windows: Back after a restart$')); Shot 'welcome'
Press '^Close the welcome for good'; Check 'Skip closes it for good' (Until 5 { -not (One '^Close the welcome for good') })
Calm; Until 3 { Small } | Out-Null
Shot 'home'; $s = Shape_
Check 'a pill at the top center' ($s.T -le 1 -and $s.H -lt 40 -and [Math]::Abs($s.X - $bounds.Width / 2) -le 3) "$($s.L),$($s.T) $($s.W)x$($s.H)"

# Opening
Calm; $before = Front; To $s.X $s.Y; Check 'the pointer opens it' (Until 3 { (Shape_).H -gt 150 }); Start-Sleep -m 400; Shot 'panel'
Check 'the keyboard stays where it was' (Has $before) "'$before' -> '$(Front)'"
Check 'the port is listed with its program' (Until 20 { One '^Stop python on port 3000$' })
Check 'and with what runs there' ([bool](One 'http\.server 3000'))
$before = Front; $h = (Shape_).H; $r = (Need '^Collapse Ports$').Current.BoundingRectangle; To ([int]$r.X + 40) ([int]($r.Y + $r.Height / 2)); Button $true; Button $false; Start-Sleep -m 600
Check 'a click on a section folds it' ((Shape_).H -lt $h -and (One '^Expand Ports$')) "$h -> $((Shape_).H)"; Check 'and leaves the keyboard alone' (Has $before) "'$before' -> '$(Front)'"
Press '^Expand Ports$'; Close_; Check 'the keyboard is back after a screen reader pressed a button' (Has $before) "'$before' -> '$(Front)'"
$s = Shape_; Check 'it closes when the pointer leaves' ($s.H -ge 20 -and $s.H -lt 40) "$($s.W)x$($s.H)"

# Context
To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 400
Check 'the kubectl context is listed by its cluster' (Until 15 { One '^shop-staging$' }); Check 'with its namespace' ([bool](One '^namespace payments$'))
Check 'the AWS profile, with its time' ([bool](One '^shop-dev$') -and [bool](One '^\d+m left$')) "$(One 'm left$' | ForEach-Object { $_.Current.Name })"
Press '^Mark shop-staging as production$'; Check 'a context can be marked as production' (Until 5 { One '^Prod$' }); Shot 'context'
Press '^Stop treating shop-staging as production$'; Check 'and not' (Until 5 { -not (One '^Prod$') })
# kubectl config use-context, on the made-up kubeconfig: no cluster is asked.
if (Get-Command kubectl -ErrorAction Ignore) {
  Press '^Switch the kubectl context$'; Check 'Switch lists the other contexts' (Until 5 { One '^Switch to kind-dev$' }); Shot 'switch'
  Press '^Switch to kind-dev$'; Check 'and switches with kubectl' (Until 50 { (One '^kind-dev$') -and (Select-String -Quiet 'current-context: kind-dev' "$fake\kubeconfig") })
  $back = kubectl config use-context 'arn:aws:eks:eu-west-1:111122223333:cluster/shop-staging' --kubeconfig "$fake\kubeconfig" 2>&1 | Out-String
  Check 'and back' (Until 30 { One '^shop-staging$' }) "kubectl: $($back.Trim()); file: $(Select-String -SimpleMatch 'current-context' "$fake\kubeconfig")"
} else { Write-Host 'SKIP  switching the context: no kubectl' }
Close_; Check 'the keyboard is back after that' (Has $before) "'$before' -> '$(Front)'"

# Running commands
$s = Shape_; To $s.X $s.Y; Button $true; Button $false; Start-Sleep -m 700
Check 'a click on the pill leaves the keyboard alone' (Has $before) "'$before' -> '$(Front)'"
Click_ '^Run a command$'; Start-Sleep -m 500
Check 'the run box takes the keyboard' ((Front) -eq 'Localhost Control Center') (Front)
Run_ "cd '$work'"; Check 'cd moves it' (Until 10 { One 'lcc work$' })
Click_ '^Command$'; Keys 'cd ap{TAB}'; Check 'Tab completes a folder' (Until 5 { (Value '^Command$') -eq 'cd api\' }) (Value '^Command$')
Keys '{ENTER}'; Check 'and Enter goes there' (Until 10 { One 'lcc work.api$' }); Run_ 'cd ..'
Run_ 'ping -n 90 127.0.0.1'; Start-Sleep 2
Run_ "# two lines`n'one'`nGet-Location | ForEach-Object Path"
Check 'lines run in order beside another command' (Until 60 { (Value "^Output of 'one'") -match "(?s)> 'one'\s+one.*lcc work" }) (Value "^Output of 'one'")
Check 'and the first still runs' (Until 10 { One '^Stop ping' })
Shot 'run-box'
Run_ "cd api; 'x'"; Check 'the folder follows' (Until 60 { One 'lcc work.api$' })
Press '^Save ping .* to Bookmarks$'; Check 'a bookmark' (Until 10 { One '^Remove ping .* from Bookmarks$' })
Press '^Close the run box$'; Check 'the bookmark says it runs' (Until 5 { One '^Stop ping -n 90 127\.0\.0\.1 and everything it started$' }); Shot 'bookmark-running'
Click_ '^Run a command$'
Run_ 'kubectl delete pod web-1'; Check 'a cluster change is refused' (Until 10 { One 'may change a cluster' })
Shot 'refused'; Press '^Dismiss$'
Run_ "cmd /c exit 7"; Check 'a failure says so' (Until 60 { One 'cmd /c exit 7, Failed, exit 7' })
# Windows lets a second python server share the port: this one wants it alone.
Run_ '$env:PORT=3000; [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, [int]$env:PORT).Start()'; Check 'a taken port says who has it' (Until 60 { One '^Port 3000 is in use: python, running' }); Shot 'port-taken'; Press '^Dismiss$'
Press '^Stop ping -n 90 127\.0\.0\.1$'; Check 'Stop ends it, with Ctrl-C' (Until 3 { -not (Get-Process PING -ErrorAction Ignore) })
# Run on the bookmark: in the run box, in its folder, and no terminal window opens.
Press '^Close the run box$'; Press '^Run ping .* here, in '
Check 'Run on a bookmark runs it in the app' (Until 15 { One '^Stop ping -n 90 127\.0\.0\.1 and everything it started$' }) ; Start-Sleep 1
Until 15 { $script:ping = Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" | Select-Object -First 1; $ping } | Out-Null; $shell = if ($ping) { Get-CimInstance Win32_Process -Filter "ProcessId=$($ping.ParentProcessId)" }
Check 'in the run box, not in a terminal window' ($shell -and $shell.ParentProcessId -eq $app.Id) "$($shell.Name), started by $($shell.ParentProcessId)"; Shot 'bookmark-runs'
Press '^Stop ping -n 90 127\.0\.0\.1 and everything it started$'; Check 'Stop on the bookmark ends it' (Until 20 { -not (Get-Process PING -ErrorAction Ignore) })
Press '^Close the run box$'; Click_ '^Run a command$'
Run_ 'mkdir shop | Out-Null'; Check 'a folder is made' (Until 60 { One 'mkdir shop.*, Done' })
Click_ '^Command$'; Keys 'cd sh{TAB}'; Check 'Tab knows the new folder' (Until 5 { (Value '^Command$') -eq 'cd shop\' }) (Value '^Command$')
Type_ 'Command' ''; Click_ '^Command$'; Keys 'cd zz{TAB}x'; Check 'Tab stays in the field' ((Value '^Command$') -eq 'cd zzx') (Value '^Command$')

# A toast, worktrees and an agent
Type_ 'Command' ''
# In a console window of its own, minimized: Show brings it forward.
$agent = Start-Process conhost.exe -ArgumentList "`"$work\bin\claude.exe`" -n 600 127.0.0.1" -WorkingDirectory "$work\repo-login" -PassThru -WindowStyle Minimized
Run_ "cd '$repo'"; Check 'cd into a repository' (Until 10 { One 'lcc work.repo$' })
Run_ 'Start-Sleep 6; exit 4'; Press '^Close the run box$'; Close_; $typing = Front
Check 'a failure after the panel closed shows a toast' (Until 15 { One '^Failed: Start-Sleep failed, exit 4' }); Start-Sleep -m 600; Shot 'toast'
$s = Shape_; Check 'below the bar' ($s.T -le 1 -and $s.W -ge 200 -and $s.H -lt 100) "$($s.L),$($s.T) $($s.W)x$($s.H)"
Check 'and leaves the keyboard alone' (Has $typing) "'$typing' -> '$(Front)'"
Click_ '^Failed: Start-Sleep failed'; Check 'a click on it opens the panel at the command' (Until 5 { One '^Output of Start-Sleep' })
Check 'without the keyboard' (Has $typing) "'$typing' -> '$(Front)'"
Press '^Close the run box$'
Check 'the worktrees of that repository are listed' (Until 60 { One '^feat/login$' }); Check 'with their changes, read once the panel is open' (Until 30 { One '^1 changed$' })
# Making and removing worktrees
Press '^New worktree$'; Check 'the + opens a form' (Until 10 { One '^Branch name$' })
Type_ 'Branch name' 'feat/pay'; Check 'the folder follows the branch' (Until 5 { (Value '^Folder$') -match 'repo-feat-pay$' }) (Value '^Folder$')
Press '^Create the worktree$'; Check 'a worktree is made' (Until 60 { One '^feat/pay$' }); Check 'beside the others' (Test-Path "$work\repo-feat-pay"); Shot 'new-worktree'
Press '^Remove feat/login$'; Check 'one with changes stays' (Until 30 { One 'has 1 uncommitted file' }); Press '^Dismiss$'
Press '^Lock feat/pay'; Check 'a lock' (Until 15 { One '^Locked$' }); Press '^Remove feat/pay$'; Check 'a locked one stays' (Until 30 { One 'is locked' }); Press '^Dismiss$'; Press '^Unlock feat/pay$'
Press '^Remove feat/pay$'; Check 'it asks first' (Until 30 { One '^Remove feat/pay now$' }); Shot 'remove-worktree'; Start-Sleep 1
Press '^Remove feat/pay now$'; Check 'to the Recycle Bin' (Until 60 { -not (Test-Path "$work\repo-feat-pay") -and (One 'Moved feat/pay to the Recycle Bin') })
Check 'the branch stays' ((git -C $repo branch --list feat/pay) -match 'feat/pay')
Check 'a coding agent is found' (Until 20 { One '^Claude Code$' }); Check 'with its folder' ([bool](One '^repo-login$')); Shot 'worktrees-agents'
Click_ "^Show Claude Code's window$"; Check "Show brings the agent's window forward" (Until 5 { (Front) -match 'claude|conhost' }) (Front); Shot 'agent-window'
Get-Process claude -ErrorAction Ignore | Stop-Process -ErrorAction Ignore; Stop-Process -Id $agent.Id -ErrorAction Ignore; Calm
# AWS credentials that run out in four and a half minutes: a toast says so.
"[shop-dev]`naws_session_token = not-real`nx_security_token_expires = $((Get-Date).ToUniversalTime().AddMinutes(4.5).ToString('o'))`n" | Set-Content "$fake\aws-credentials"
Close_; Check 'a toast before AWS credentials run out' (Until 45 { One '^Warning: AWS session: \dm left' }); Shot 'aws-toast'
Click_ '^Warning: AWS session'; Check 'a click opens the panel at Context' (Until 5 { One '^Copy aws sso login|^shop-dev$' })
$s = Shape_; if ($s.H -lt 100) { To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 500 }
Click_ '^Run a command$'; Run_ "cd '$work'"; Check 'and back' (Until 10 { One 'lcc work$' })

# The keys everyone knows
Type_ 'Command' 'echo one two'; Click_ '^Command$'; Set-Clipboard 'before'; Keys '^a' '^c'; Check 'Ctrl+A and Ctrl+C copy it' ((Get-Clipboard -Raw) -eq 'echo one two') (Get-Clipboard -Raw)
Keys '^a' '^x'; Check 'Ctrl+X cuts' ((Value '^Command$') -eq ''); Keys '^v'; Check 'Ctrl+V pastes' ((Value '^Command$') -eq 'echo one two') (Value '^Command$')
Keys '^z'; Check 'Ctrl+Z undoes it' ((Value '^Command$') -eq '') (Value '^Command$'); Keys '^y'; Check 'Ctrl+Y does it again' ((Value '^Command$') -eq 'echo one two') (Value '^Command$')
$block = "echo `"a`" 'b' -- é`r`necho two"; Set-Clipboard $block; Keys '^a' '^v'; Check 'a pasted block stays as it is, and does not run' ((Value '^Command$').Trim() -replace "`r", '' -eq ($block -replace "`r", '') -and -not (One '^echo .*output$')) (Value '^Command$')
Type_ 'Command' 'dir'; Click_ '^Command$'; Set-Clipboard ((1..4000 | ForEach-Object { "echo $_" }) -join "`r`n"); Keys '^v'; Check 'a whole log is turned down' ((Until 5 { One 'lines, and this box takes up to 200' }) -and (Value '^Command$') -eq 'dir') (Value '^Command$').Length; Shot 'too-long'; Press '^Dismiss$'
Type_ 'Command' ''; Run_ "'copy me'"; Check 'it ran' (Until 60 { One "'copy me', Done" }); Click_ "^Output of 'copy me'"; Set-Clipboard 'before'; Keys '^a' '^c'; Check 'the output can be copied' ((Get-Clipboard -Raw).Trim() -eq 'copy me') (Get-Clipboard -Raw)
Click_ '^Command$'

# The menu
Click_ '^Menu$'; function Menu_ { $uia::RootElement.FindFirst($tree::Descendants, (New-Object Windows.Automation.PropertyCondition $uia::NameProperty, 'Quit Localhost Control Center')) }
Check 'the menu opens' (Until 5 { Menu_ }); Shot 'menu'; [void][U]::SetCursorPos(200, 560); Start-Sleep -m 30; [U]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -m 15; [U]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
Check 'a quick click elsewhere closes it' (Until 2 { -not (Menu_) }); Start-Sleep 1
$s = Shape_; if ($s.H -lt 100) { To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 500 }
# Left open with words in it: a click elsewhere closes it, and it must not ask for the
# keyboard again when the pointer only passes.
Type_ 'Command' 'left here'; Click_ '^Command$'; Away; Check 'it waits while there are words in the field' ((Shape_).H -gt 100)
Calm; Check 'a click elsewhere closes it' (Until 3 { Small }); $typing = Front; Start-Sleep 1; $s = Shape_; To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 500
Check 'pointing at it leaves the keyboard alone' ((Value '^Command$') -eq 'left here' -and $typing -match 'Notepad' -and (Has $typing)) (Front)
Click_ '^Command$'; Check 'a click in the field takes it' ((Front) -eq 'Localhost Control Center')
Keys '{ESC}'; Check 'Esc gives it back' (Has $typing) "'$typing' <- '$(Front)'"
$other = Start-Process notepad -PassThru; Until 15 { $script:w = Get-Process -Id $other.Id -ErrorAction Ignore; $w.MainWindowHandle -ne 0 } | Out-Null; Start-Sleep 1
$s = Shape_; if ($s.H -lt 100) { To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 500 }; Click_ '^Run a command$'; Stop-Process -Id $other.Id; Start-Sleep 1; Press '^Close the run box$'
Check 'closed meanwhile, the next program gets the keyboard' (Has $typing) (Front)

# Commands from PowerShell: an event sent as the hook sends it.
$name = (Get-Content "$data\events.pipe" -Raw).Trim()
function Send($json) { $p = New-Object IO.Pipes.NamedPipeClientStream('.', $name, [IO.Pipes.PipeDirection]::Out); $p.Connect(2000); $b = [Text.Encoding]::UTF8.GetBytes("$json`n"); $p.Write($b, 0, $b.Length); $p.Dispose() }
Close_; Send ('{"type":"command_finished","command":"npm test","exit_code":1,"duration":12,"cwd":' + (ConvertTo-Json $work) + '}')
Check 'a command from PowerShell shows a toast' (Until 10 { One '^Failed: npm failed, exit 1' }); Shot 'shell-toast'
Click_ '^Failed: npm failed'; Check 'which opens Commands' (Until 5 { One '^Run npm test again in a new terminal window$' })
Send '{"type":"command_finished","command":"kubectl delete pod web-1","exit_code":0,"duration":30}'
Check 'a cluster change is for copying only' ((Until 10 { One '^Copy kubectl delete pod web-1$' }) -and -not (One '^Run kubectl delete pod web-1 again'))
# Only on GitHub's throwaway machine: its own profile, never a person's.
if ($env:GITHUB_ACTIONS -eq 'true') {
  Press '^Clear the list of commands$'; Press '^Set up the PowerShell hook$'; Check 'the card shows the line' (Until 20 { One '^Add the line$' }); Shot 'hook-card'
  # Windows PowerShell is left out where its policy runs no scripts (Windows 11's own): then PowerShell 7.
  Press '^Add the line$'; $documents = [Environment]::GetFolderPath('MyDocuments')
  Check 'the line is in a profile' (Until 10 { $script:hooked = @(@{ Shell = 'powershell'; File = "$documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1" }, @{ Shell = 'pwsh'; File = "$documents\PowerShell\Microsoft.PowerShell_profile.ps1" }) | Where-Object { (Test-Path $_.File) -and (Get-Content $_.File -Raw) -match 'lcc\.ps1' } | Select-Object -First 1; $hooked }) "$($hooked.File)"
  & $hooked.Shell -NoLogo -NonInteractive -Command "`$now = [datetime]::Now; Add-History -InputObject ([pscustomobject]@{ CommandLine = 'Start-Sleep 11'; ExecutionStatus = [Management.Automation.Runspaces.PipelineState]'Completed'; StartExecutionTime = `$now.AddSeconds(-11); EndExecutionTime = `$now }); `$null = prompt"
  Check 'a real PowerShell with that profile reports' (Until 15 { One '^Start-Sleep 11$' }) "$($hooked.Shell)"
}
Close_

# Ports and containers
$s = Shape_; if ($s.H -lt 100) { To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 500 }
$two = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', '$a=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,3101);$a.Start();$b=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,3102);$b.Start();Start-Sleep 600'
$listens = Until 30 { @(Get-NetTCPConnection -LocalPort 3101, 3102 -State Listen -ErrorAction Ignore).Count -eq 2 }
Check 'a program with two ports is one row' (Until 20 { One '^Show the ports of powershell$' }) "its two ports listen: $listens"; Press '^Show the ports of powershell$'
Check 'which opens to list them' (Until 5 { One '^Stop powershell on port 3102$' })
Press '^Name port 3101$'; Type_ 'Name for port 3101' 'shop web'; Key 13; Check 'a port can be named' (Until 5 { One '^shop web$' }); Stop-Process -Id $two.Id
# A stand-in kubectl that only listens, as a port-forward would.
powershell -NoProfile -Command "Add-Type -OutputType ConsoleApplication -OutputAssembly '$work\bin\kubectl.exe' -TypeDefinition 'public static class P { public static void Main(string[] a) { var l = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, int.Parse(a[2].Split(new[]{'':''})[0])); l.Start(); System.Threading.Thread.Sleep(600000); } }'"
$pf = Start-Process "$work\bin\kubectl.exe" -ArgumentList 'port-forward', 'svc/fake', '3200:80' -WorkingDirectory $work -PassThru -WindowStyle Hidden
Check 'a port-forward has its own row' (Until 20 { One '^Stop the port-forward to svc/fake$' })
Close_; Stop-Process -Id $pf.Id; Check 'one that ends by itself says so' (Until 20 { One '^Failed: port-forward svc/fake :3200 stopped' }); Shot 'tunnel-toast'
Click_ '^Failed: port-forward svc/fake'; Check 'and stays, with Restart' ((Until 5 { (Shape_).H -gt 150 }) -and (Until 5 { One '^Restart port-forward svc/fake in a new terminal window$' }))
Click_ '^Stop python on port 3000$' 2; Check 'a double-click does not end it' (-not $server.HasExited); Check 'it asks' (Until 3 { One '^End python on port 3000 now$' }); Shot 'asks'
Start-Sleep 1; Click_ '^End python on port 3000 now$'; Check 'and then ends the server' (Until 8 { $server.HasExited })
# GitHub's machine does not always have it running.
if (Get-Service docker -ErrorAction Ignore) { Start-Service docker -ErrorAction Continue; Until 60 { docker version -f '{{.Server.Version}}' 2>$null } | Out-Null }
$image = if (Get-Command docker -ErrorAction Ignore) { 1..2 | ForEach-Object { docker pull -q mcr.microsoft.com/windows/nanoserver:ltsc2025 | Out-Null }; docker images -q 2>$null | Select-Object -First 1 }
if ($image) {
  docker create --name lcc-test $image ping -t localhost | Out-Null
  Check 'a container is listed' (Until 15 { One '^Start lcc-test$' }); Press '^Start lcc-test$'
  Check 'it starts' (Until 60 { (docker inspect -f '{{.State.Running}}' lcc-test) -eq 'true' -and (One '^Stop lcc-test$') }); Shot 'containers'
  Press '^Details of lcc-test$'; Check 'the details of a container open' (Until 10 { One '^Running, up ' }); Check 'with what it uses' (Until 20 { One '^\d+(\.\d)?%$' }); Shot 'container-details'
  Press '^Hide the details of lcc-test$'
  docker create --name lcc-exits --label com.docker.compose.project=shop --label com.docker.compose.service=job $image cmd /c "ping -n 25 localhost > nul & exit 3" | Out-Null
  Check 'a Compose service is shown' (Until 15 { One '^shop/job$' })
  Close_; docker start lcc-exits | Out-Null
  Check 'a container that stops says so in a toast' (Until 90 { One '^Failed: lcc-exits stopped, 3\. Exited with code 3' }); Shot 'container-toast'
  Click_ '^Failed: lcc-exits stopped'; Check 'a click opens the panel at Containers' (Until 5 { One '^Collapse Containers$' }); Check 'and mutes its alerts' (Until 5 { One '^alerts muted$' })
  docker rm -f lcc-exits | Out-Null
  Press '^Stop lcc-test$'; Start-Sleep 1; Press '^Stop lcc-test now$'; Check 'it stops' (Until 60 { (docker inspect -f '{{.State.Running}}' lcc-test) -eq 'false' }); docker rm -f lcc-test | Out-Null
} elseif ($env:PROCESSOR_ARCHITECTURE -ne 'ARM64') { Check 'containers could be tested' $false
} else { Write-Host "SKIP  containers: $(if (Get-Command docker -ErrorAction Ignore) { 'no image on this machine' } else { 'no Docker' })" }
Close_

# The shortcut, from the program that has the keyboard.
function Shortcut { foreach ($k in 0x11, 0x12, 0x10, 0x4C) { [U]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4C, 0x10, 0x12, 0x11) { [U]::keybd_event($k, 0, 2, [UIntPtr]::Zero) }; Start-Sleep -m 600 }
Calm; $typing = Front; Shortcut
Check 'Ctrl+Alt+Shift+L opens the panel' (Until 3 { (Shape_).H -gt 150 }); Check 'with the keyboard in it' ((Front) -eq 'Localhost Control Center') (Front)
Key 27; Check 'Esc closes it' (Until 3 { Small }); Check 'and gives the keyboard back' (Has $typing) "'$typing' <- '$(Front)'"

# Moving
Drag ($bounds.Width - 40) 400 'dragging'; $s = Shape_; Shot 'right'
Check 'it snaps to the right edge' ([Math]::Abs($area.Right - 6 - $s.R) -le 3 -and $s.H -gt $s.W) "right at $($s.R) of $($area.Right), $($s.W)x$($s.H)"
To $s.X $s.Y; Until 3 { (Shape_).H -gt 150 } | Out-Null; Start-Sleep -m 400; $s = Shape_; Shot 'right-panel'
Check 'the panel stays on the screen there' ($s.R -le $area.Right -and $s.B -le $area.Bottom -and $s.T -ge 0 -and $s.W -gt 300) "$($s.L),$($s.T) $($s.W)x$($s.H)"; Close_
# Again, as if the disk were almost full.
$env:LCC_DISK_WARN_BELOW = '0.99'; Stop-Process -Id $app.Id; Launch; $s = Shape_; Check 'it remembers its place' ([Math]::Abs($area.Right - 6 - $s.R) -le 3)
Check 'a toast when the disk is almost full' (Until 90 { One '^Warning: Disk is almost full' }); Shot 'disk-toast'; Remove-Item Env:LCC_DISK_WARN_BELOW
Click_ '^Warning: Disk is almost full'; Check 'with what to clean up, in its own section' (Until 10 { One '^Hide the disk warning until tomorrow$' }); Shot 'disk'
Press '^Hide the disk warning until tomorrow$'; Close_; $s = Shape_
Drag 300 ($area.Bottom - 20); $s = Shape_; Shot 'bottom'; Check 'it stays above the taskbar' ([Math]::Abs($area.Bottom - 6 - $s.B) -le 3) "bottom at $($s.B) of $($area.Bottom)"
$s = Shape_; To $s.X $s.Y; Button $true; To 600 300; To 620 320; Until 3 { $script:m = Shape_; [Math]::Abs($m.X - 620) -le 8 } | Out-Null; Check 'a drag carries it' ([Math]::Abs($m.X - 620) -le 8 -and [Math]::Abs($m.Y - 320) -le 8) "$($m.X),$($m.Y)"; Key 27; Button $false; Away; $s = Shape_; Check 'Esc puts it back' ([Math]::Abs($area.Bottom - 6 - $s.B) -le 3) "$($s.X),$($s.Y)"
Drag 30 300; $s = Shape_; Check 'it snaps to the left edge' ([Math]::Abs($s.L - 6) -le 3) "left at $($s.L)"
Drag ([int]($bounds.Width / 2) + 40) 15; $s = Shape_; Check 'it goes home near the top center' ($s.T -le 1 -and [Math]::Abs($s.X - $bounds.Width / 2) -le 3) "$($s.X),$($s.T)"

# Out of the way
$window = (Get-Process -Id $notepad.Id -ErrorAction Ignore).MainWindowHandle; if (-not $window) { $window = (Get-Process notepad | Where-Object MainWindowHandle | Select-Object -First 1).MainWindowHandle }
[void][U]::ShowWindow($window, 3); [void][U]::SetForegroundWindow($window); Start-Sleep 1; $s = Shape_; Shot 'maximized'
Check 'only a lip over a maximized window' ($s.H -le 8 -and $s.W -gt 60) "$($s.W)x$($s.H)"
To $s.X 2; Check 'which still opens' (Until 3 { (Shape_).H -gt 150 }); Close_
[void][U]::ShowWindow($window, 9)
$film = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "Add-Type -A System.Windows.Forms; `$f = New-Object Windows.Forms.Form; `$f.Text = 'A film'; `$f.FormBorderStyle = 'None'; `$f.WindowState = 'Normal'; `$f.StartPosition = 'Manual'; `$f.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds; `$f.BackColor = 'Navy'; `$f.Add_Shown({ `$f.Activate() }); [void]`$f.ShowDialog()"
Until 40 { (Front) -eq 'A film' } | Out-Null; Start-Sleep 1; Shot 'full-screen'; Check 'gone in full screen' ((Front) -eq 'A film' -and (Shape_).R -lt 0) (Front); Stop-Process -Id $film.Id; Start-Sleep 2
Check 'and back after it' (Until 5 { (Shape_).R -gt 0 })

# A browser keeps its window maximized in full screen.
$chrome = "$env:ProgramFiles\Google\Chrome\Application\chrome.exe"
if (Test-Path $chrome) {
  Start-Process $chrome -ArgumentList '--start-maximized', '--no-first-run', '--no-default-browser-check', "`"--user-data-dir=$env:TEMP\lcc chrome`"", 'about:blank'; Until 30 { (Front) -match 'Chrome' } | Out-Null; Start-Sleep 3
  $s = Shape_; Check 'a lip over a browser' ($s.H -ge 1 -and $s.H -le 8) "$($s.W)x$($s.H)"; Shot 'browser'
  if ((Front) -match 'Chrome') { Key 0x7A; Start-Sleep 3 }; Shot 'browser-full-screen'; Check 'gone over a full-screen browser' ((Shape_).R -lt 0) "$((Shape_).W)x$((Shape_).H)"
  Get-Process chrome -ErrorAction Ignore | Stop-Process -Force -ErrorAction Ignore; Start-Sleep 2
} else { Write-Host 'SKIP  a browser' }

$p = Get-Process -Id $app.Id; $cpu = $p.CPU; Start-Sleep 10; $p.Refresh()
Write-Host "at rest: $([int]($p.WorkingSet64 / 1MB)) MB, $([Math]::Round(($p.CPU - $cpu) * 10, 1))% of one core; the program is $([int]((Get-Item $Exe).Length / 1MB)) MB"
Stop-Process -Id $app.Id; Stop-Process -Id $notepad.Id -ErrorAction Ignore
Write-Host "$failed failed"; exit $failed
