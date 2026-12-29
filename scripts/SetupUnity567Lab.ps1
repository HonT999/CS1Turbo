# Isolated Unity 5.6.7f1 installer, license check, AssetBundle builder & RX 6500 XT lab runner.
# Never modifies Cities: Skylines install or CS1 Turbo v1.2.3.
# Never bypasses UAC elevation or Unity licensing.
param(
    [switch]$DownloadOnly,
    [switch]$Install,
    [switch]$BuildAndRun,
    [string]$UnityDir = 'C:\Unity\5.6.7f1',
    [string]$InstallerPath = "$env:USERPROFILE\Downloads\Unity567\UnitySetup64-5.6.7f1.exe"
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$labProj = Join-Path $root 'unity-lab'
$unityUrl = 'https://download.unity3d.com/download_unity/e80cc3114ac1/Windows64EditorInstaller/UnitySetup64-5.6.7f1.exe'
$unityExe = Join-Path $UnityDir 'Editor\Unity.exe'

function Ensure-Installer {
    if (-not (Test-Path -LiteralPath $InstallerPath)) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $InstallerPath) | Out-Null
        Write-Host "Downloading official Unity 5.6.7f1 installer..." -ForegroundColor Cyan
        $wc = New-Object System.Net.WebClient
        $wc.DownloadFile($unityUrl, $InstallerPath)
    }
    $sig = Get-AuthenticodeSignature -LiteralPath $InstallerPath
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Unity Technologies') {
        throw "Authenticode signature verification FAILED for $InstallerPath (Status=$($sig.Status), Subject=$($sig.SignerCertificate.Subject))"
    }
    $hash = (Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256).Hash
    Write-Host "Installer verified: $InstallerPath (Valid Unity signature, SHA256=$hash)" -ForegroundColor Green
}

if ($DownloadOnly) {
    Ensure-Installer
    return
}

if ($Install) {
    Ensure-Installer
    if (Test-Path -LiteralPath $unityExe) {
        Write-Host "Unity 5.6.7f1 already installed at $unityExe" -ForegroundColor Green
    } else {
        New-Item -ItemType Directory -Force -Path $UnityDir | Out-Null
        $probe = Join-Path $UnityDir '.write_probe'
        try {
            'ok' | Set-Content -LiteralPath $probe -ErrorAction Stop
            Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
        } catch {
            throw "Target directory $UnityDir is not writable. Re-run in Administrator PowerShell or specify a writable -UnityDir."
        }
        Write-Host "Installing Unity 5.6.7f1 silently to $UnityDir ..." -ForegroundColor Cyan
        $p = Start-Process -FilePath $InstallerPath -ArgumentList "/S", "/D=$UnityDir" -Wait -PassThru
        if ($p.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $unityExe)) {
            throw "Unity installer failed (exit=$($p.ExitCode)). If Windows requires elevation, re-run from an Administrator PowerShell window."
        }
        Write-Host "Unity 5.6.7f1 installed: $unityExe" -ForegroundColor Green
    }
}

if ($BuildAndRun) {
    if (-not (Test-Path -LiteralPath $unityExe)) {
        throw "Unity 5.6.7f1 not found at $unityExe. Run with -Install first."
    }
    $ulf = Get-ChildItem 'C:\ProgramData\Unity' -Filter 'Unity_v5*.ulf' -ErrorAction SilentlyContinue
    if (-not $ulf) {
        Write-Host @"
No Unity 5.x license file (Unity_v5*.ulf) found in C:\ProgramData\Unity.
Note: Modern Unity Hub 4.x writes Unity_lic.ulf, which Unity 5.6.7f1 does NOT accept.
Unity 5.6.7f1 does NOT support -createManualActivationFile / -manualLicenseFile CLI flags (added in Unity 2018.3).
To activate Unity 5.6.7f1 officially (including accounts created via Google SSO):
  Path A (GUI Login): Run "$unityExe" interactively, sign in with your Unity ID
    (for Google SSO accounts, set a Unity ID password at https://id.unity.com if prompted),
    and activate Unity Personal.
  Path B (GUI Manual Activation): In "$unityExe" choose Manual Activation -> Save License Request
    (Unity_v5.x.alf), upload at https://license.unity3d.com/manual (note: offline .ulf issuance for
    Unity Personal may be restricted on the portal), then Manual Activation -> Load License.
  Then re-run: .\scripts\SetupUnity567Lab.ps1 -BuildAndRun
"@ -ForegroundColor Yellow
        throw 'Unity 5.x license activation required before batchmode build.'
    }

    $logPath = Join-Path $labProj 'Builds\unity_build.log'
    New-Item -ItemType Directory -Force -Path (Join-Path $labProj 'Builds') | Out-Null
    Write-Host 'Building DX11 AssetBundle + Lab Player in Unity 5.6.7f1 batchmode...' -ForegroundColor Cyan
    $u = Start-Process -FilePath $unityExe -ArgumentList "-quit", "-batchmode", "-nographics", "-projectPath", "`"$labProj`"", "-executeMethod", "CS1TurboLabBuilder.RunAll", "-logFile", "`"$logPath`"" -Wait -PassThru
    if ($u.ExitCode -ne 0) {
        throw "Unity batchmode build failed (exit=$($u.ExitCode)). Check $logPath"
    }

    $playerExe = Join-Path $labProj 'Builds\Player\InstancingLab.exe'
    if (-not (Test-Path -LiteralPath $playerExe)) { throw "Missing player output: $playerExe" }
    Write-Host 'Running InstancingLab.exe on RX 6500 XT (-force-d3d11 -autorun)...' -ForegroundColor Cyan
    $resJson = Join-Path $labProj 'Builds\Player\LabResults\lab_results.json'
    if (Test-Path -LiteralPath $resJson) { Remove-Item -LiteralPath $resJson -Force }
    $run = Start-Process -FilePath $playerExe -WorkingDirectory (Split-Path -Parent $playerExe) -ArgumentList '-force-d3d11', '-autorun', '-screen-width', '800', '-screen-height', '600', '-screen-fullscreen', '0' -PassThru
    if (-not $run.WaitForExit(60000)) {
        try { $run.Kill() } catch {}
        throw "InstancingLab.exe timed out after 60s and was terminated."
    }
    if (-not (Test-Path -LiteralPath $resJson)) {
        throw "Missing lab results JSON: $resJson (player exit=$($run.ExitCode))"
    }
    $j = Get-Content -LiteralPath $resJson -Raw | ConvertFrom-Json
    Write-Host "`nGPU: $($j.gpu_name) | API: $($j.gpu_api) | SM: $($j.gpu_shader_level) | VRAM: $($j.gpu_vram_mb) MB | Instancing: $($j.supports_instancing) | Bundle: $($j.asset_bundle_check)" -ForegroundColor Green
    $j.results | Format-Table -AutoSize | Out-Host
    if ($run.ExitCode -ne 0) { throw "InstancingLab reported failure (exit=$($run.ExitCode))" }
    if (-not $j.asset_bundle_ok) { throw "AssetBundle verification failed: $($j.asset_bundle_check)" }
    if (@($j.results).Count -ne 8) { throw "Expected 8 lab result rows, got $(@($j.results).Count)" }
    foreach ($r in $j.results) {
        if (-not $r.supported) { throw "Unsupported lab case: $($r.path) / $($r.mode)" }
        if ([double]$r.mean_abs_diff -gt 3.0) { throw "Parity failure: $($r.path) / $($r.mode) mean_abs_diff=$($r.mean_abs_diff) > 3.0" }
    }
}

if (-not $DownloadOnly -and -not $Install -and -not $BuildAndRun) {
    Write-Host 'Usage: .\scripts\SetupUnity567Lab.ps1 [-DownloadOnly] [-Install] [-BuildAndRun]' -ForegroundColor Cyan
    if (Test-Path -LiteralPath $InstallerPath) { Ensure-Installer }
    Write-Host "Unity 5.6.7f1 installed: $(Test-Path -LiteralPath $unityExe) ($unityExe)"
}
