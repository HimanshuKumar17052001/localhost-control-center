# Builds the Windows app into windows\dist\<arch>: one program that needs nothing
# installed. The guard is published first, since the app carries it.
#   ./windows/build.ps1 [-Arch x64|arm64]
param([ValidateSet('x64', 'arm64')] [string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }))
$ErrorActionPreference = 'Stop'
# Not compressed: a compressed program is unpacked into memory and stays there. The
# download is a zip instead.
$root = $PSScriptRoot
$out = Join-Path $root "dist/$Arch"
if (Test-Path $out) { Remove-Item $out -Recurse }
function Publish { dotnet publish @args -c Release -r "win-$Arch" -v q --nologo; if ($LASTEXITCODE) { throw "publish failed" } }
Publish (Join-Path $root 'src/Guard') -o (Join-Path $root "obj/guard-$Arch")
$guard = Join-Path $root "obj/guard-$Arch/guard.exe"
Publish (Join-Path $root 'src/App') -o $out "-p:GuardExe=$guard" '-p:PublishSingleFile=true' --self-contained true '-p:IncludeNativeLibrariesForSelfExtract=true' '-p:DebugType=none'
Get-ChildItem $out, $guard | ForEach-Object { '{0}  {1:n1} MB' -f $_.Name, ($_.Length / 1MB) }
