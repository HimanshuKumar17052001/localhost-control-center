using System.Diagnostics;
using System.Text;

namespace Lcc;

/// A PowerShell profile the hook's line can go in: one per shell that is installed.
public sealed record ProfileTarget(string Shell, string Path, string Program);

/// The PowerShell hook, the Windows side of shell/lcc.zsh: it tells the app when a command
/// typed in one of the user's PowerShell windows ran 10 seconds or more, or failed after 2
/// seconds or more, and which AWS profile and kubeconfig the newest shell uses. The app
/// writes it into its folder; a line in the user's profile runs it only if it is there, and
/// that line is added only after the user saw it and clicked (ProfileEditor).
public static class ShellHook
{
    public const string FileName = "lcc.ps1";

    /// The line for the profile. Under %LOCALAPPDATA% it names the folder by its variable,
    /// so it stays plain ASCII, which every encoding a profile may have keeps as it is.
    public static string ProfileLine(string dataFolder, string? localAppData = null)
    {
        localAppData ??= Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        // Windows paths, also when the tests run elsewhere.
        var script = dataFolder.TrimEnd('\\') + "\\" + FileName;
        if (script.StartsWith(localAppData.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase))
        {
            var path = "$env:LOCALAPPDATA" + script[localAppData.TrimEnd('\\').Length..];
            return $"if (Test-Path -LiteralPath \"{path}\") {{ . \"{path}\" }}";
        }
        var quoted = PowerShellText.Quote(script);
        return $"if (Test-Path -LiteralPath {quoted}) {{ . {quoted} }}";
    }

    /// The profiles of the shells that are installed, the ones `$PROFILE` names
    /// (Microsoft.PowerShell_profile.ps1), which Windows Terminal, the console and VS Code's
    /// terminal all run. They run last, after profile.ps1: the line at their end comes
    /// after a prompt that starship, oh-my-posh or posh-git set up there, as their guides
    /// say, and posh-git still finds the prompt it expects. Both shells have their own.
    /// Documents is where Windows says it is, which may be in OneDrive: PowerShell looks
    /// there too.
    public static List<ProfileTarget> Targets(string? documents = null, string? pwsh = null, string? windowsPowerShell = null)
    {
        documents ??= Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
        windowsPowerShell ??= Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        pwsh ??= CommandRun.FindShell() is var shell && Path.GetFileName(shell).Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase) ? shell : null;
        var list = new List<ProfileTarget>();
        if (pwsh is not null) list.Add(new ProfileTarget("PowerShell 7", Path.Combine(documents, "PowerShell", "Microsoft.PowerShell_profile.ps1"), pwsh));
        list.Add(new ProfileTarget("Windows PowerShell", Path.Combine(documents, "WindowsPowerShell", "Microsoft.PowerShell_profile.ps1"), windowsPowerShell));
        return list;
    }

    /// Writes the script into the app's folder, only when it changed: an open shell may be
    /// reading it. With a byte order mark, which Windows PowerShell needs to read the
    /// folder's name right when it isn't plain ASCII.
    public static void Install(string dataFolder)
    {
        var path = Path.Combine(dataFolder, FileName);
        var bytes = new UTF8Encoding(true).GetPreamble().Concat(Encoding.UTF8.GetBytes(Script(CommandEventServer.NameFile(dataFolder)))).ToArray();
        try
        {
            if (File.Exists(path) && File.ReadAllBytes(path).AsSpan().SequenceEqual(bytes)) return;
            Directory.CreateDirectory(dataFolder);
            File.WriteAllBytes(path + ".new", bytes);
            File.Move(path + ".new", path, true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    /// What a shell's execution policy says, as `Get-ExecutionPolicy` in it answers, with
    /// no profile run: also what a group policy decides. Null when it didn't answer.
    public static string? Policy(string program)
    {
        var start = new ProcessStartInfo(program) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true };
        foreach (var argument in (string[])["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "Get-ExecutionPolicy"]) start.ArgumentList.Add(argument);
        // The app's own would answer for this process, not for the user's windows.
        start.Environment.Remove("PSExecutionPolicyPreference");
        try
        {
            using var process = Process.Start(start);
            if (process is null) return null;
            process.StandardInput.Close();
            var output = process.StandardOutput.ReadToEndAsync();
            _ = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(15000)) { try { process.Kill(true); } catch (Exception) { } return null; }
            return output.Result.Trim() is { Length: > 0 } policy ? policy : null;
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException or InvalidOperationException) { return null; }
    }

    /// Why a shell with this policy would not run the hook, or null when it would. The app
    /// never changes a policy: that is the user's to decide.
    public static string? Blocks(string shell, string? policy) => policy switch
    {
        "Restricted" or "Default" => $"{shell} runs no scripts here (its execution policy is {policy}), so no profile either. It is left out.",
        // A signed profile would no longer be signed with a line added.
        "AllSigned" => $"{shell} runs only signed scripts here (AllSigned): a line added to its profile would stop the profile from running. It is left out.",
        _ => null,
    };

    /// The hook. It works in Windows PowerShell 5.1 and PowerShell 7, wraps the prompt the
    /// user has (posh-git, oh-my-posh, starship), and leaves `$?` and `$LASTEXITCODE` as the
    /// command left them, for that prompt and for the next command. It never prints and
    /// never throws, and only a command worth reporting costs it a moment: when the app
    /// isn't running, the file with the pipe's name is gone.
    public static string Script(string nameFile) => """
        # Localhost Control Center: tells the app when a long or failed command finishes in
        # this PowerShell, and which AWS profile and kubeconfig it uses. Written by the app;
        # the line in your profile runs it only while it is there.
        #
        # Settings, as variables ($LCC_MIN_SECONDS = 30) or environment variables:
        #   LCC_MIN_SECONDS       report commands that ran at least this long (default 10)
        #   LCC_MIN_FAIL_SECONDS  report failures that ran at least this long (default 2)
        #   LCC_IGNORE            programs never reported (an array, or names with spaces)
        # A command typed with a space in front is never reported.
        # In a scope of its own, so nothing but $__lcc and the prompt is left behind.
        & { try {
            $old = Get-Variable -Name __lcc -Scope Global -ValueOnly -ErrorAction Ignore
            $global:__lcc = @{
                file = '<name file>'
                seen = $(try { (Get-History -Count 1).Id } catch { $null })
                code = $(if (Test-Path variable:global:LASTEXITCODE) { $global:LASTEXITCODE } else { $null })
                env = $null
                # PowerShell 7 can make sure the pipe is the user's own, by the owner of this
                # shell's token: in a window run as administrator that is Administrators,
                # never the app, so it is left to the pipe's own access list there.
                only = $(try { $me = [Security.Principal.WindowsIdentity]::GetCurrent(); $me.Owner -eq $me.User } catch { $false })
                ignore = @('vim', 'nvim', 'vi', 'nano', 'edit', 'less', 'more', 'man', 'top', 'htop', 'btop', 'ssh', 'mosh', 'tmux', 'screen', 'watch', 'tail', 'fzf', 'lazygit', 'lazydocker', 'k9s', 'wsl', 'bash', 'cmd', 'pwsh', 'powershell')
            }
            $global:__lcc.number = {
                param($name, $default)
                $value = Get-Variable -Name $name -Scope Global -ValueOnly -ErrorAction Ignore
                if ($null -eq $value) { $value = [Environment]::GetEnvironmentVariable($name) }
                $parsed = 0.0
                if ($null -ne $value -and [double]::TryParse("$value", [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed) -and $parsed -ge 0) { $parsed } else { $default }
            }
            $global:__lcc.json = {
                param($text)
                if ($null -eq $text) { return 'null' }
                '"' + ("$text" -replace '\\', '\\' -replace '"', '\"' -replace "`r", '\r' -replace "`n", '\n' -replace "`t", '\t' -replace '[\x00-\x1f]', '') + '"'
            }
            $global:__lcc.send = {
                param($line)
                $name = $null
                # Gone while the app isn't running; asked first, so $Error stays as it was.
                if (-not [IO.File]::Exists($global:__lcc.file)) { return }
                try { $name = [IO.File]::ReadAllText($global:__lcc.file).Trim() } catch { return }
                if ($name -cnotmatch '^LocalhostControlCenter-[0-9a-f]{32}$') { return }
                $pipe = $null
                try {
                    # Not one another user made under that name after the app had gone.
                    $pipe = if ($PSVersionTable.PSEdition -eq 'Core' -and $global:__lcc.only) { New-Object System.IO.Pipes.NamedPipeClientStream('.', $name, [System.IO.Pipes.PipeDirection]::Out, [System.IO.Pipes.PipeOptions]::CurrentUserOnly) }
                        else { New-Object System.IO.Pipes.NamedPipeClientStream('.', $name, [System.IO.Pipes.PipeDirection]::Out) }
                    $pipe.Connect(50)
                    $bytes = [Text.Encoding]::UTF8.GetBytes($line + "`n")
                    $pipe.Write($bytes, 0, $bytes.Length)
                    $pipe.Flush()
                } catch { } finally { if ($pipe) { $pipe.Dispose() } }
            }
            # The first program of the line, without its folder and ending, past & and sudo.
            $global:__lcc.program = {
                param($line)
                foreach ($word in ($line.Trim() -split '\s+')) {
                    if ($word -in '&', '.', 'sudo') { continue }
                    $name = [IO.Path]::GetFileNameWithoutExtension($word.Trim('"', "'"))
                    # Get-Alias takes wildcards, and no empty name.
                    if ($name -eq '' -or $name -match '[*?\[\]]') { return $name.ToLowerInvariant() }
                    $alias = @(Get-Alias -Name $name -ErrorAction Ignore)
                    if ($alias.Count -eq 1) { $name = [IO.Path]::GetFileNameWithoutExtension($alias[0].Definition) }
                    return $name.ToLowerInvariant()
                }
                ''
            }
            # Whether a quick failure may be a port that is taken: the app then says who has it.
            $global:__lcc.port = {
                param($line)
                $line -match '--port|--bind|--listen|port=' -or $line -cmatch '\s(-p|-P|-b|-l|--publish)\s*\d' -or $line -match '[a-z0-9]:\d{2,5}\b' -or
                    $line -match 'vite|next|nuxt|astro|flask|rails|uvicorn|gunicorn|hugo|jekyll|webpack|http-server|live-server|runserver|http\.server|ng serve|gatsby|expo|storybook|json-server|artisan serve|docker run|compose up|port-forward' -or
                    $line -match '(npm|yarn|pnpm|bun)\s+(run\s+)?(dev|start|serve|preview)'
            }
            # The commands with their aliases resolved, as only this shell knows them, when
            # that changes anything: `k delete pod x` may change a cluster.
            $global:__lcc.resolve = {
                param($line)
                $tokens = $null; $errors = $null; $changed = $false
                $tree = [System.Management.Automation.Language.Parser]::ParseInput($line, [ref]$tokens, [ref]$errors)
                $calls = foreach ($call in $tree.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    $words = @($call.CommandElements | ForEach-Object { $_.Extent.Text })
                    for ($i = 0; $i -lt 10 -and "$($words[0])" -notmatch '^$|[*?\[\]]' -and ($alias = @(Get-Alias -Name $words[0] -ErrorAction Ignore)).Count -eq 1; $i++) { $words[0] = $alias[0].Definition; $changed = $true }
                    $words -join ' '
                }
                if ($changed) { @($calls) -join "`n" } else { $null }
            }
            $global:__lcc.environment = {
                $now = "$env:AWS_PROFILE|$env:AWS_DEFAULT_PROFILE|$env:KUBECONFIG"
                if ($now -ceq $global:__lcc.env) { return }
                $global:__lcc.env = $now
                $profileName = if ($env:AWS_PROFILE) { $env:AWS_PROFILE } else { $env:AWS_DEFAULT_PROFILE }
                & $global:__lcc.send ('{"type":"shell_env","aws_profile":' + (& $global:__lcc.json $profileName) + ',"kubeconfig":' + (& $global:__lcc.json $env:KUBECONFIG) + ',"shell_pid":' + $PID + '}')
            }
            $global:__lcc.report = {
                param($ok, $code)
                $state = $global:__lcc
                & $state.environment
                $entry = Get-History -Count 1
                if ($null -eq $entry -or $entry.Id -eq $state.seen) { return }
                $state.seen = $entry.Id
                # $LASTEXITCODE stays from the last program: only a new value is this command's.
                $previous = $state.code
                $state.code = $code
                $line = [string]$entry.CommandLine
                if ($line.Trim().Length -eq 0 -or $line.StartsWith(' ')) { return }
                $status = "$($entry.ExecutionStatus)"
                $exit = if ($status -eq 'Stopped' -or $code -eq -1073741510) { 130 }
                    elseif ($ok -and $status -ne 'Failed') { 0 }
                    elseif ($code -is [int] -and $code -ne 0 -and $code -ne $previous) { $code }
                    else { 1 }
                $seconds = ($entry.EndExecutionTime - $entry.StartExecutionTime).TotalSeconds
                $least = & $state.number 'LCC_MIN_SECONDS' 10
                $failed = $exit -ne 0 -and $exit -ne 130
                if ($failed) { $least = [Math]::Min($least, (& $state.number 'LCC_MIN_FAIL_SECONDS' 2)) }
                $quick = $false
                if ($seconds -lt $least) {
                    if (-not ($failed -and (& $state.port $line))) { return }
                    $quick = $true
                }
                $ignore = Get-Variable -Name LCC_IGNORE -Scope Global -ValueOnly -ErrorAction Ignore
                if ($null -eq $ignore -and $env:LCC_IGNORE) { $ignore = $env:LCC_IGNORE -split '\s+' }
                if ($null -eq $ignore) { $ignore = $state.ignore }
                if ((& $state.program $line) -in @($ignore)) { return }
                $resolved = try { & $state.resolve $line } catch { $null }
                $terminal = if ($env:TERM_PROGRAM) { $env:TERM_PROGRAM } elseif ($env:WT_SESSION) { 'Windows Terminal' } else { $null }
                $shell = "$(if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }) $($PSVersionTable.PSVersion)"
                $finished = ([DateTimeOffset]$entry.EndExecutionTime).ToUnixTimeMilliseconds() / 1000.0
                $invariant = [Globalization.CultureInfo]::InvariantCulture
                $event = '{"type":"command_finished","command":' + (& $state.json $line) + ',"exit_code":' + $exit + ',"duration":' + $seconds.ToString('0.###', $invariant) +
                    ',"cwd":' + (& $state.json (Get-Location -PSProvider FileSystem).ProviderPath) + ',"term_program":' + (& $state.json $terminal) + ',"shell":' + (& $state.json $shell) +
                    ',"shell_pid":' + $PID + ',"finished_at":' + $finished.ToString('0.###', $invariant)
                if ($quick) { $event += ',"quick":true' }
                if ($resolved) { $event += ',"resolved":' + (& $state.json $resolved) }
                & $state.send ($event + '}')
            }
            # Wraps the prompt there is now, unless it is wrapped already.
            $global:__lcc.wrap = {
                $current = Get-Item function:prompt -ErrorAction Ignore
                if ($current -and $current.Definition -match 'lcc-prompt-wrapper') { return }
                $global:__lcc.inner = if ($current) { $current.ScriptBlock } else { { "PS $($executionContext.SessionState.Path.CurrentLocation)$('>' * ($nestedPromptLevel + 1)) " } }
                function global:prompt {
                    # lcc-prompt-wrapper: Localhost Control Center (lcc.ps1)
                    $lccOk = $global:?
                    $lccHad = Test-Path variable:global:LASTEXITCODE
                    $lccCode = if ($lccHad) { $global:LASTEXITCODE } else { $null }
                    try { & $global:__lcc.report $lccOk $lccCode } catch { }
                    if ($global:__lcc.idled -and $global:__lcc.idle) { try { Remove-Job -Job $global:__lcc.idle -Force -ErrorAction Ignore } catch { }; $global:__lcc.idle = $null }
                    if ($lccHad) { $global:LASTEXITCODE = $lccCode }
                    # The prompt it wraps sees $? as the command left it.
                    if ($lccOk) { $null = 0 } else { Write-Error 'lcc' -ErrorAction Ignore }
                    $lccText = & $global:__lcc.inner
                    if ($lccHad) { $global:LASTEXITCODE = $lccCode }
                    $lccText
                    # Last, for the next command line.
                    if ($lccOk) { $null = 0 } else { Write-Error 'lcc' -ErrorAction Ignore }
                }
            }
            $current = Get-Item function:prompt -ErrorAction Ignore
            # Sourced again: the prompt is wrapped already, around the one it had.
            if ($current -and $current.Definition -match 'lcc-prompt-wrapper') { $global:__lcc.inner = if ($old) { $old.inner } else { { 'PS> ' } } }
            else { & $global:__lcc.wrap }
            # Once the shell waits for its first command, the profiles are done: a prompt one
            # of them set after this line (starship, oh-my-posh) is wrapped then.
            # Its job goes at the next prompt, so a prompt that counts jobs doesn't count it.
            try { $global:__lcc.idle = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action { try { & $global:__lcc.wrap } catch { }; $global:__lcc.idled = $true } } catch { }
        } catch { } }
        """.Replace("'<name file>'", PowerShellText.Quote(nameFile));
}
