param(
    [ValidateSet("x64", "ARM64")]
    [string]$Platform = "x64",
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release"
)

$ErrorActionPreference = "Stop"
$dotnet = Get-Command dotnet -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
if (-not $dotnet) {
    $local = Join-Path $env:LOCALAPPDATA "Microsoft\dotnet\dotnet.exe"
    if (Test-Path $local) { $dotnet = $local } else { throw ".NET 8 SDK not found." }
}

$rid = if ($Platform -eq "ARM64") { "win-arm64" } else { "win-x64" }

Push-Location $PSScriptRoot
try {
    & $dotnet publish Portside.App\Portside.App.csproj -c $Configuration -r $rid -p:Platform=$Platform --self-contained true
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}
