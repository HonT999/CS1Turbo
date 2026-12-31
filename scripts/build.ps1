param(
    [switch]$NoDeploy,
    [switch]$SpikeDiag,
    [switch]$RenderDiag,
    [switch]$Isolated
)
$ErrorActionPreference = 'Stop'

$proj = Split-Path -Parent $PSScriptRoot
$csc = 'C:\Windows\Microsoft.NET\Framework64\v3.5\csc.exe'
$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
$localMods = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines\Addons\Mods"
$harmonyApi = "$localMods\CSM.ModSyncFix\CitiesHarmony.API.dll"
$harmonyDll = "$localMods\Harmony\CitiesHarmony.Harmony.dll"
$outDir = "$proj\build"
$defines = @()
if ($SpikeDiag) { $defines += 'SPIKE_DIAG' }
if ($RenderDiag) { $defines += 'RENDER_DIAG' }
if ($Isolated -or $defines.Count) {
    $NoDeploy = $true
    $variant = if ($defines.Count) { $defines -join '-' } else { 'off' }
    if ($RenderDiag) {
        $outDir = Join-Path $outDir "v13-diag\$variant"
    } else {
        $outDir = Join-Path $outDir "clean-130\$variant"
    }
}
$outDll = "$outDir\CS1Turbo.dll"
$deployDir = "$localMods\CS1Turbo"

New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$sources = Get-ChildItem "$proj\src" -Filter '*.cs' -Recurse | Sort-Object FullName | ForEach-Object { $_.FullName }
Write-Output "Compiling $($sources.Count) C# 3.0 source files..."

$refs = @(
    "$managed\mscorlib.dll",
    "$managed\System.dll",
    "$managed\System.Core.dll",
    "$managed\System.Xml.dll",
    "$managed\UnityEngine.dll",
    "$managed\ColossalManaged.dll",
    "$managed\ICities.dll",
    "$managed\Assembly-CSharp.dll",
    $harmonyApi,
    $harmonyDll
)

$args = @(
    '/target:library',
    "/out:$outDll",
    '/optimize+',
    '/noconfig',
    '/nostdlib+',
    '/warn:3'
)
if ($defines.Count) { $args += '/define:' + ($defines -join ';') }
$treeBundle = Join-Path $proj 'assets\bundles\cs1turbo-trees-win.bundle'
if (Test-Path -LiteralPath $treeBundle) {
    $args += "/resource:$treeBundle,CS1Turbo.Resources.cs1turbo-trees-win.bundle"
    Write-Output "Embedding tree shader bundle: $treeBundle ($((Get-Item -LiteralPath $treeBundle).Length) bytes)"
}
$vehicleBundle = Join-Path $proj 'assets\bundles\cs1turbo-vehicles-win.bundle'
if (Test-Path -LiteralPath $vehicleBundle) {
    $args += "/resource:$vehicleBundle,CS1Turbo.Resources.cs1turbo-vehicles-win.bundle"
    Write-Output "Embedding vehicle shader bundle: $vehicleBundle ($((Get-Item -LiteralPath $vehicleBundle).Length) bytes)"
}
$buildingBundle = Join-Path $proj 'assets\bundles\cs1turbo-buildings-win.bundle'
if (Test-Path -LiteralPath $buildingBundle) {
    $args += "/resource:$buildingBundle,CS1Turbo.Resources.cs1turbo-buildings-win.bundle"
    Write-Output "Embedding building shader bundle: $buildingBundle ($((Get-Item -LiteralPath $buildingBundle).Length) bytes)"
}
foreach ($r in $refs) { $args += "/reference:$r" }
foreach ($s in $sources) { $args += $s }

& $csc @args
if ($LASTEXITCODE -ne 0) {
    throw "csc.exe failed with exit code $LASTEXITCODE"
}

$fi = Get-Item $outDll
Write-Output "BUILD OK: $outDll ($([math]::Round($fi.Length/1KB,1)) KB)"

# Reflection sanity check
$asm = [System.Reflection.Assembly]::LoadFrom($outDll)
Write-Output "ImageRuntimeVersion: $($asm.ImageRuntimeVersion)"
$types = @()
try { $types = $asm.GetTypes() } catch [System.Reflection.ReflectionTypeLoadException] { $types = $_.Exception.Types | Where-Object { $_ } }
Write-Output "Types ($($types.Count)): $(($types | ForEach-Object { $_.Name }) -join ', ')"

if (-not $NoDeploy) {
    New-Item -ItemType Directory -Force -Path $deployDir | Out-Null
    Copy-Item $outDll "$deployDir\CS1Turbo.dll" -Force
    Copy-Item $harmonyApi "$deployDir\CitiesHarmony.API.dll" -Force
    foreach ($extra in @("$proj\LICENSE", "$proj\THIRD_PARTY_NOTICES.md", "$proj\workshop\PreviewImage.png")) {
        if (Test-Path $extra) { Copy-Item $extra "$deployDir\$(Split-Path -Leaf $extra)" -Force }
    }
    Write-Output "DEPLOYED to $deployDir"
}
