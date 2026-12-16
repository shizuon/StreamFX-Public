#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ObsRoot,
    [Parameter(Mandatory)][string]$PluginRoot
)

$ErrorActionPreference = 'Stop'
$ObsRoot = (Resolve-Path -LiteralPath $ObsRoot).Path
$PluginRoot = (Resolve-Path -LiteralPath $PluginRoot).Path
foreach ($path in @("$ObsRoot/bin/64bit/obs64.exe", "$PluginRoot/StreamFX.dll", "$PluginRoot/data")) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing required package entry: $path" }
}

$run = Join-Path ([IO.Path]::GetTempPath()) ("streamfx-smoke-" + [guid]::NewGuid().ToString('N'))
$portable = Join-Path $run 'obs'
$evidence = Join-Path $run 'evidence'
$config = Join-Path $portable 'config/obs-studio'
$scenes = Join-Path $config 'basic/scenes'
$profile = Join-Path $config 'basic/profiles/Smoke'
$streamfxConfig = Join-Path $config 'plugin_config/StreamFX'
$plugins = Join-Path $portable 'plugins'
$bin = Join-Path $portable 'bin/64bit'
$obs = $null
try {
    $null = New-Item -ItemType Directory -Path $scenes, $profile, $streamfxConfig, $plugins, $evidence -Force
    if ($env:GITHUB_OUTPUT) { Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "evidence-dir=$evidence" }
    Write-Host "OBS smoke test evidence: $evidence"

    # A fresh portable copy isolates plugin discovery, profiles, and logs from other OBS installations.
    Get-ChildItem -LiteralPath $ObsRoot | Where-Object Name -NotIn @('config', 'plugins', 'obs-plugins') |
        Copy-Item -Destination $portable -Recurse
    Copy-Item -LiteralPath $PluginRoot -Destination "$plugins/StreamFX" -Recurse
    '{"updater.automation":false}' | Set-Content "$streamfxConfig/config.json" -Encoding utf8NoBOM
    "[General]`nFirstRun=true`n[Basic]`nProfile=Smoke`nProfileDir=Smoke`nSceneCollection=Smoke`nSceneCollectionFile=Smoke" |
        Set-Content "$config/user.ini" -Encoding utf8NoBOM
    @"
[General]
Name=Smoke
[Video]
BaseCX=128
BaseCY=128
OutputCX=128
OutputCY=128
FPSCommon=30
[Output]
Mode=Simple
[SimpleOutput]
FilePath=$($evidence.Replace('\', '/'))
"@ | Set-Content "$profile/basic.ini" -Encoding utf8NoBOM

    $collection = @{
        name = 'Smoke'
        version = 2
        current_scene = 'Scene'
        current_program_scene = 'Scene'
        sources = @(@{ name = 'Scene'; id = 'scene'; settings = @{ items = @() } })
        modules = @{ 'scripts-tool' = @(@{ path = "$PSScriptRoot/windows-smoke.lua"; settings = @{} }) }
    }
    $collection | ConvertTo-Json -Depth 8 | Set-Content "$scenes/Smoke.json" -Encoding utf8NoBOM

    # The default D3D11 adapter can be Windows' software renderer on hosted runners.
    $arguments = @('--portable', '--multi', '--disable-updater', '--disable-missing-files-check', '--verbose')
    $obs = Start-Process -FilePath "$bin/obs64.exe" -WorkingDirectory $bin -ArgumentList $arguments -PassThru
    $deadline = [DateTime]::UtcNow.AddMinutes(2)
    do {
        if ($obs.HasExited) { throw "OBS exited before the screenshot (code $($obs.ExitCode))" }
        $log = Get-ChildItem "$config/logs/*.txt" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($log -and (Select-String -LiteralPath $log.FullName -Pattern 'Saved screenshot to' -Quiet)) { break }
        if ([DateTime]::UtcNow -ge $deadline) { throw 'Timed out waiting for OBS to render the filtered source' }
        Start-Sleep -Milliseconds 500
    } while ($true)

    $obs.Refresh()
    $expectedDll = (Resolve-Path "$plugins/StreamFX/StreamFX.dll").Path
    if ($expectedDll -notin $obs.Modules.FileName) { throw "OBS did not load $expectedDll" }
    $frame = Get-ChildItem -LiteralPath $evidence -Filter '*.png' | Select-Object -First 1
    if (-not $frame) { throw 'OBS did not write an SDR screenshot to the smoke profile output folder' }
    Add-Type -AssemblyName System.Drawing
    $bitmap = [Drawing.Bitmap]::new($frame.FullName)
    try {
        if ($bitmap.Width -ne 128 -or $bitmap.Height -ne 128) { throw "Unexpected screenshot dimensions $($bitmap.Size)" }
        # A 50% X scale leaves the red center and clears both sides of the source.
        foreach ($x in @(8, 40, 88, 120)) {
            $pixel = $bitmap.GetPixel($x, 64)
            $isInside = $x -ge 32 -and $x -lt 96
            if (($isInside -and $pixel.R -lt 230) -or (-not $isInside -and $pixel.R -gt 20) -or
                $pixel.G -gt 20 -or $pixel.B -gt 20) {
                throw "Unexpected 3D Transform pixel at ($x, 64): $pixel"
            }
        }
    } finally {
        $bitmap.Dispose()
    }
    Select-String -LiteralPath $log.FullName -Pattern 'Loading up D3D11 on adapter|D3D11 loaded successfully' |
        ForEach-Object { Write-Host $_.Line }
    Write-Host "OBS rendered the half-width red source using $expectedDll"

    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while (-not $obs.HasExited -and [DateTime]::UtcNow -lt $deadline) {
        $obs.Refresh()
        $null = $obs.CloseMainWindow()
        $null = $obs.WaitForExit(1000)
    }
    if (-not $obs.HasExited) { throw 'OBS did not close within 30 seconds' }
    if ($obs.ExitCode -ne 0) { throw "OBS exited with code $($obs.ExitCode)" }
} catch {
    Get-ChildItem "$config/logs/*.txt" -ErrorAction SilentlyContinue |
        ForEach-Object { Get-Content -LiteralPath $_.FullName -Tail 100 }
    throw
} finally {
    if ($obs -and -not $obs.HasExited) {
        $obs.Kill($true)
        $obs.WaitForExit()
    }
    Get-ChildItem "$config/logs/*.txt" -ErrorAction SilentlyContinue | Copy-Item -Destination $evidence
    if (Test-Path -LiteralPath $portable) { Remove-Item -LiteralPath $portable -Recurse -Force }
}
