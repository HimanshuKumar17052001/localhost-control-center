namespace Lcc;

/// The PowerShell code around a command from the run box. It works in Windows PowerShell
/// 5.1 and in PowerShell 7, after the user's own profile, so aliases and functions work.
///
/// PowerShell's own parser reads the command before anything runs: every call in it, with
/// aliases resolved, is checked against the cluster rule. The stand-ins (Guard) then come
/// first on the PATH and check what is really called, also by scripts. Several lines run
/// in order, each shown before its output, and the first that fails ends the run: what
/// follows `cd build` must not run elsewhere.
public static class RunScript
{
    /// Text between these is for the app. The key is new for every run and only the shell
    /// has it, so nothing a command prints is taken for a mark.
    public const char Mark = '\x01';

    /// Reads the command, with the aliases of the profile, and says whether it is to run:
    /// `$lcc.verdict` is 'cluster' or 'unchecked' when not. Needs `$lcc.command`, `.guard`
    /// and `.tools`.
    public const string Check = """
        $lcc.check = Join-Path $lcc.guard 'guard.exe'
        # 'cluster' or 'unchecked' when it is not to run, else nothing.
        $lcc.verdict = & {
            if (-not (Test-Path -LiteralPath $lcc.check)) { return 'unchecked' }
            $lcc.tokens = $null; $lcc.errors = $null
            $lcc.tree = [System.Management.Automation.Language.Parser]::ParseInput($lcc.command, [ref]$lcc.tokens, [ref]$lcc.errors)
            # What Get-Command finds at a path is called without being looked up again.
            if ($lcc.command -match 'get-command|gcm' -and $lcc.command -match "[\\/]($($lcc.tools -join '|'))") { return 'cluster' }
            foreach ($call in $lcc.tree.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                $words = @($call.CommandElements | ForEach-Object { if ($_ -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $_.Value } else { $_.Extent.Text } })
                for ($i = 0; $i -lt 10 -and ($alias = Get-Alias -Name $words[0] -ErrorAction Ignore); $i++) { $words[0] = $alias.Definition }
                # A path in a variable cannot be read here, and Start-Process asks nobody.
                if ($words[0] -eq 'Start-Process' -and $lcc.command -match ($lcc.tools -join '|') -and @($call.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] }).Count) { return 'cluster' }
                if (($words -join ' ') -match ($lcc.tools -join '|')) {
                    # Not a 0 left over from the profile, should the check not start.
                    $global:LASTEXITCODE = -1
                    & $lcc.check --check @words | Out-Null
                    if ($LASTEXITCODE -eq 3) { return 'cluster' }
                    if ($LASTEXITCODE -ne 0) { return 'unchecked' }
                }
            }
        }
        """;

    /// The stand-ins first on the PATH, and in the way of a tool that is called by its full
    /// path, for as long as the command runs. Needs `$lcc.guard` and `.tools`.
    public const string Guard = """
        # The stand-ins first on the PATH as it is now: the profile, a line before or a tool
        # such as mise may have changed it. Only for what is installed, so nothing looks
        # installed that is not.
        $lcc.front = {
            if ($lcc.busy) { return }
            $lcc.busy = $true
            $folders = @($env:PATH -split ';' | Where-Object { $_ -and -not $_.StartsWith($lcc.guard, 'OrdinalIgnoreCase') })
            $env:PATH = $folders -join ';'
            $installed = @($lcc.tools | Where-Object { Get-Command $_ -CommandType Application -ErrorAction Ignore })
            $lcc.lead = @($installed | ForEach-Object { Join-Path $lcc.guard $_ }) -join ';'
            $env:PATH = (@($lcc.lead | Where-Object { $_ }) + $folders) -join ';'
            $lcc.busy = $false
        }
        # Called by its full path, from a variable, a function or an alias, a tool is not
        # looked for on the PATH: its stand-in takes the call all the same, and runs that
        # copy of it.
        $lcc.standIns = @{}
        foreach ($tool in $lcc.tools) { $lcc.standIns[$tool] = $ExecutionContext.InvokeCommand.GetCommand([IO.Path]::Combine($lcc.guard, $tool, "$tool.exe"), 'Application') }
        & $lcc.front
        $ExecutionContext.InvokeCommand.PostCommandLookupAction = {
            param($name, $found)
            $real = $found.Command
            for ($i = 0; $i -lt 10 -and $real -is [System.Management.Automation.AliasInfo]; $i++) { $real = $real.ResolvedCommand }
            if ($real -isnot [System.Management.Automation.ApplicationInfo] -and $real -isnot [System.Management.Automation.ExternalScriptInfo]) { return }
            # A program or a script is about to start, and it looks for its tools itself.
            if (-not "$env:PATH".StartsWith($lcc.lead, 'OrdinalIgnoreCase')) { & $lcc.front }
            $tool = [IO.Path]::GetFileNameWithoutExtension($real.Path).ToLowerInvariant()
            if (-not $lcc.standIns[$tool]) { return }
            if ($real.Path.StartsWith($lcc.guard, 'OrdinalIgnoreCase')) { [Environment]::SetEnvironmentVariable('LCC_GUARD_REAL', $null); return }
            [Environment]::SetEnvironmentVariable('LCC_GUARD_REAL', $real.Path)
            $found.Command = $lcc.standIns[$tool]
        }

        """;

    /// The command in parts, one per line as typed at a prompt: `$lcc.parts`.
    public const string Parts = """
        # Statements on one line are one part, as typed at a prompt.
        $lcc.parts = New-Object Collections.ArrayList
        $lcc.line = -1
        foreach ($statement in $lcc.tree.EndBlock.Statements) {
            $from = $statement.Extent.StartOffset; $to = $statement.Extent.EndOffset
            if ($statement.Extent.StartLineNumber -le $lcc.line) { $lcc.parts[$lcc.parts.Count - 1][1] = $to } else { [void]$lcc.parts.Add(@($from, $to)) }
            $lcc.line = $statement.Extent.EndLineNumber
        }
        """;

    public const string Text = Prelude + "\n" + Check + "\n" + Refuse + "\n" + Guard + "\n" + Parts + "\n" + Run;

    const string Prelude = """
        $ErrorActionPreference = 'Continue'
        $ProgressPreference = 'SilentlyContinue'
        try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }
        if ($PSStyle) { $PSStyle.OutputRendering = 'PlainText' }
        $lcc = @{ command = $env:LCC_RUN_COMMAND; folder = $env:LCC_RUN_FOLDER; guard = $env:LCC_RUN_GUARD; key = $env:LCC_RUN_KEY; tools = $env:LCC_RUN_TOOLS -split ' '; code = 0 }
        Remove-Item Env:LCC_RUN_* -ErrorAction Ignore
        $lcc.mark = { param($text) [Console]::Out.Write("$([char]1)lcc:$($lcc.key):$text$([char]1)`n"); [Console]::Out.Flush() }
        try { Set-Location -LiteralPath $lcc.folder -ErrorAction Stop } catch { & $lcc.mark 'folder'; exit 1 }

        """;

    const string Refuse = """
        if ($lcc.verdict) { & $lcc.mark $lcc.verdict; exit 1 }
        """;

    const string Run = """
        & $lcc.mark 'start'
        if ($lcc.errors.Count) {
            $lcc.errors | ForEach-Object { [Console]::Error.WriteLine("Line $($_.Extent.StartLineNumber): $($_.Message)") }
            & $lcc.mark "end:1:$($lcc.folder)"; exit 1
        }
        foreach ($part in $lcc.parts) {
            $lcc.text = $lcc.command.Substring($part[0], $part[1] - $part[0])
            if ($lcc.parts.Count -gt 1) { [Console]::Out.WriteLine("> $($lcc.text)") }
            & $lcc.front
            $global:LASTEXITCODE = 0
            $lcc.ok = $false
            try { . ([scriptblock]::Create($lcc.text + "`n`$lcc.ok = `$?")) | Out-Default } catch { [Console]::Error.WriteLine($_.ToString()) }
            if ($LASTEXITCODE -ne 0) { $lcc.code = $LASTEXITCODE } elseif (-not $lcc.ok) { $lcc.code = 1 }
            if ($lcc.code -ne 0) { break }
        }
        & $lcc.mark "end:$($lcc.code):$((Get-Location -PSProvider FileSystem).ProviderPath)"
        exit $lcc.code
        """;
}
