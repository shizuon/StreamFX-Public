#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ObsRoot,
    [Parameter(Mandatory)][string]$PluginRoot
)

$ErrorActionPreference = 'Stop'
$ObsRoot = (Resolve-Path -LiteralPath $ObsRoot).Path
$PluginRoot = (Resolve-Path -LiteralPath $PluginRoot).Path
foreach ($path in @("$ObsRoot/bin/64bit/obs64.exe", "$ObsRoot/core", "$ObsRoot/data",
                    "$PluginRoot/StreamFX.dll", "$PluginRoot/data", "$PSScriptRoot/windows-smoke.lua")) {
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
$logs = Join-Path $config 'logs'
$obs = $null
try {
    $null = New-Item -ItemType Directory -Path $scenes, $profile, $streamfxConfig, $plugins, $logs, $evidence -Force
    if ($env:GITHUB_OUTPUT) { Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "evidence-dir=$evidence" }
    Write-Host "OBS smoke test evidence: $evidence"

    # OBS 33 ships built-ins under core. Leave both third-party trees and user config behind.
    Copy-Item -LiteralPath "$ObsRoot/bin", "$ObsRoot/core", "$ObsRoot/data" -Destination $portable -Recurse
    Copy-Item -LiteralPath $PluginRoot -Destination "$plugins/StreamFX" -Recurse
    $expectedDll = (Resolve-Path -LiteralPath "$plugins/StreamFX/StreamFX.dll").Path
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($expectedDll)
    # StreamFX checks the upper 32 bits (major, minor) before honoring the About flag.
    @{
        Version = ([long]$version.FileMajorPart -shl 48) -bor ([long]$version.FileMinorPart -shl 32)
        'UI.HaveShownAboutStreamFX' = $true
    } | ConvertTo-Json | Set-Content -LiteralPath "$streamfxConfig/config.json" -Encoding utf8NoBOM

    # What's New is independent of --disable-updater, including on the beta channel.
    @"
[General]
InfoLastVersion=$([long]::MaxValue)
InfoLastBetaVersion=$([long]::MaxValue)
InfoIncrement=$([int]::MaxValue)
BrowserHWAccel=false
[Audio]
DisableAudioDucking=false
[Video]
Renderer=Direct3D 11
"@ | Set-Content -LiteralPath "$config/global.ini" -Encoding utf8NoBOM
    @'
[General]
FirstRun=true
[Basic]
Profile=Smoke
ProfileDir=Smoke
SceneCollection=Smoke
SceneCollectionFile=Smoke
[BasicWindow]
SysTrayEnabled=false
'@ | Set-Content -LiteralPath "$config/user.ini" -Encoding utf8NoBOM
    @"
[General]
Name=Smoke
[Video]
BaseCX=256
BaseCY=128
OutputCX=256
OutputCY=128
FPSCommon=30
ColorFormat=I420
ColorSpace=709
[Output]
Mode=Simple
[SimpleOutput]
FilePath=$($evidence.Replace('\', '/'))
"@ | Set-Content -LiteralPath "$profile/basic.ini" -Encoding utf8NoBOM

    $collection = @{
        name = 'Smoke'
        version = 2
        current_scene = 'Scene'
        current_program_scene = 'Scene'
        sources = @(@{ name = 'Scene'; id = 'scene'; settings = @{ items = @() } })
        modules = @{ 'scripts-tool' = @(@{ path = "$PSScriptRoot/windows-smoke.lua".Replace('\', '/'); settings = @{} }) }
    }
    $collection | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$scenes/Smoke.json" -Encoding utf8NoBOM

    # DXGI can expose Microsoft's software renderer as the default adapter on a GPU-less runner.
    $start = [Diagnostics.ProcessStartInfo]::new("$bin/obs64.exe")
    $start.WorkingDirectory = $bin
    $start.UseShellExecute = $false
    $start.Arguments = '--portable --multi --disable-updater --disable-missing-files-check --verbose'
    foreach ($key in 'OBS_PLUGINS_PATH', 'OBS_LEGACY_PLUGINS_PATH', 'OBS_LEGACY_PLUGINS_DATA_PATH') {
        $null = $start.Environment.Remove($key)
    }
    $obs = [Diagnostics.Process]::Start($start)
    $failure = "Failed to initialize video|Failed to load core OBS modules|Failed to create source '(Red|Half width|Gaussian)'|" +
        '\[Lua: windows-smoke\.lua\] (Error|Failed)|\[StreamFX\] (Initializer threw|Finalizer threw|Unexpected exception)|' +
        'gs_samplerstate_destroy: called while not in a graphics context|missing (vertex|pixel) shader!'
    $deadline = [DateTime]::UtcNow.AddMinutes(2)
    do {
        if ($obs.HasExited) { throw "OBS exited before the screenshot (code $($obs.ExitCode))" }
        $log = Get-ChildItem -LiteralPath $logs -Filter '*.txt' | Select-Object -First 1
        if ($log) {
            $content = Get-Content -LiteralPath $log.FullName -Raw
            if ($content -match $failure) { throw "OBS smoke failed: $($Matches[0])" }
            if ($content -match 'StreamFX smoke: screenshot complete') { break }
        }
        if ([DateTime]::UtcNow -ge $deadline) {
            $obs.Refresh()
            throw "Timed out waiting for the filtered screenshot. OBS window: $($obs.MainWindowTitle)"
        }
        Start-Sleep -Milliseconds 500
    } while ($true)

    $obs.Refresh()
    if ($expectedDll -notin $obs.Modules.FileName) { throw "OBS did not load $expectedDll" }
    $frame = Get-ChildItem -LiteralPath $evidence -Filter '*.png' | Select-Object -First 1
    if (-not $frame) { throw 'OBS did not write an SDR screenshot to the smoke profile output folder' }
    Add-Type -AssemblyName System.Drawing
    $bitmap = [Drawing.Bitmap]::new($frame.FullName)
    try {
        if ($bitmap.Width -ne 256 -or $bitmap.Height -ne 128) { throw "Unexpected screenshot dimensions $($bitmap.Size)" }
        # The upper half has hard edges. The lower half has Gaussian falloff
        # on both sides with the same midtone in the center.
        $positions = 6, 40, 62, 65, 88, 128, 168, 190, 193, 216, 250
        $sharp = 0, 0, 0, 128, 128, 128, 128, 128, 0, 0, 0
        $blurred = 0, 21, 62, 68, 110, 128, 107, 66, 60, 18, 0
        for ($i = 0; $i -lt $positions.Count; $i++) {
            $x = $positions[$i]
            foreach ($y in 32, 96) {
                $expected = if ($y -eq 32) { $sharp[$i] } else { $blurred[$i] }
                $pixel = $bitmap.GetPixel($x, $y)
                if ([Math]::Abs($pixel.R - $expected) -gt 4 -or $pixel.G -gt 4 -or $pixel.B -gt 4) {
                    throw "Unexpected pixel at ($x, $y): $pixel, expected red $expected"
                }
            }
        }
    } finally {
        $bitmap.Dispose()
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while (-not $obs.HasExited -and [DateTime]::UtcNow -lt $deadline) {
        $obs.Refresh()
        $null = $obs.CloseMainWindow()
        $null = $obs.WaitForExit(1000)
    }
    if (-not $obs.HasExited) { throw "OBS did not close within 30 seconds. OBS window: $($obs.MainWindowTitle)" }
    if ($obs.ExitCode -ne 0) { throw "OBS exited with code $($obs.ExitCode)" }

    $content = Get-Content -LiteralPath $log.FullName -Raw
    if ($content -match $failure) { throw "OBS smoke failed: $($Matches[0])" }
    foreach ($marker in @(
        'Portable mode: true', 'Loading up D3D11 on adapter', 'D3D11 loaded successfully',
        '[StreamFX] Loaded Version', 'streamfx-prores_aw', 'streamfx-cfhd', 'streamfx-dnxhd',
        'StreamFX smoke: streamfx-filter-transform attached',
        'Saved screenshot to', '==== Shutting down', '[StreamFX] Unloaded Version'
    )) {
        if (-not $content.Contains($marker)) { throw "Missing OBS log entry: $marker" }
    }
    Select-String -LiteralPath $log.FullName -Pattern 'Loading up D3D11 on adapter|StreamFX smoke:|\[StreamFX\] (Loaded|Unloaded) Version|Number of memory leaks' |
        ForEach-Object { Write-Host $_.Line }
    Write-Host "OBS rendered 3D Transform and masked Gaussian 25 using $expectedDll and exited cleanly."
} catch {
    Get-ChildItem -LiteralPath $logs -Filter '*.txt' -ErrorAction SilentlyContinue |
        ForEach-Object { Get-Content -LiteralPath $_.FullName -Tail 100 }
    throw
} finally {
    if ($obs -and -not $obs.HasExited) {
        $obs.Kill($true)
        $obs.WaitForExit()
    }
    Get-ChildItem -LiteralPath $logs -Filter '*.txt' -ErrorAction SilentlyContinue | Copy-Item -Destination $evidence
    Get-ChildItem -LiteralPath "$config/crashes" -Filter '*.txt' -ErrorAction SilentlyContinue | Copy-Item -Destination $evidence
    if (Test-Path -LiteralPath $portable) { Remove-Item -LiteralPath $portable -Recurse -Force }
}
