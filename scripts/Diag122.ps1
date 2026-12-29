# Windows PowerShell 5.1. Run as the same Windows user. No game saves written by this script.
param([switch]$PerfNoOverlay,[switch]$AllocProfile,[switch]$ExitCheck111,[switch]$Run,[switch]$Recover,[switch]$SelfTest,[switch]$ConfirmSameScene)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$base="$root\benchmarks\backup\Quick120"
$pending="$base\pending.txt"
$d="$env:LOCALAPPDATA\Colossal Order\Cities_Skylines"
$steam='C:\Program Files (x86)\Steam'
$game="$steam\steamapps\common\Cities_Skylines"
$pm='C:\Program Files\AMD\CNext\CNext\PresentMon-x64.exe'
$dll="$d\Addons\Mods\CS1Turbo\CS1Turbo.dll"
$cfg="$d\CS1Turbo\CS1Turbo_Config.xml"
$reqPath="$d\CS1Turbo\CS1Turbo_BenchRequest.json"
$allocSrc="$d\CS1Turbo\CS1Turbo_AllocProfile.csv"
$noOverlayDll="$root\build\clean-122\GC_PERCENTILES-GC_SHADOWS-GC_LIGHTING\CS1Turbo.dll"
$noOverlayHash='4F015A148BF38956FEE3660A676CC396B473E456566C9BA4FEEC4866B7B5A7DB'
$allocDll="$root\build\clean-122\GC_PERCENTILES-GC_SHADOWS-GC_LIGHTING-ALLOC_DIAG\CS1Turbo.dll"
$allocHash='7D86F1A5A16812EDDE3AB654ED4ECBD6D0949FBF484E75DCBA5068B6807DCBEF'
$files=@($dll,$cfg,"$d\gameSettings.cgs","$d\userGameState.cgs","$d\continue_game.json","$d\content_load.json","$env:LOCALAPPDATA\Lossless Scaling\Settings.xml")
$stableHash='69CA22D2555082FB27212F9BBA430765F3B83B083A2C49FDFBEFE1DC7D9CACD5'
$saveHash='66E635635E7F134D9BA4CB122E02D4EA7792292F8492A1090C8BA40FCAD6D719'
$cfgHash='E5F1231370C19C8A136821DE0B5AB3F838919DAD12496770DAC0BD8A67A8F83C'
$pmHash='DF2F30ECD51301276B29C625C0A1085D6AA6610D8FF8AB90E5CFAA9386BD7E01'

function Digest($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Check-File($p,$expected) { if ((Digest $p) -ne $expected) {throw "SHA256 mismatch: $p"} }
function Check-Saves {
    foreach ($n in 'AutoSave','CS1Turbo_Bench_Copy') {Check-File "$d\Saves\$n.crp" $saveHash}
}
function Check-Closed {
    if (Get-Process Cities,LosslessScaling -ErrorAction SilentlyContinue) {throw 'Close Cities and Lossless Scaling (including tray) first.'}
}
function Confirm-Settings {
    $b=[IO.File]::ReadAllBytes($files[2])
    $i=[Text.Encoding]::ASCII.GetString($b).IndexOf('autoSave',[StringComparison]::Ordinal)
    if ($i -lt 1 -or $b[$i-1] -ne 8 -or $b[$i+8] -ne 0) {throw 'Autosave is not verified OFF.'}
    if ((Get-Content $files[4] -Raw | ConvertFrom-Json).title -ne 'AutoSave') {throw 'Continue Game changed.'}
    foreach ($n in 'CS1Turbo_BenchRequest.json','CS1Turbo_Session.state') {
        if (Test-Path "$d\CS1Turbo\$n") {throw "Pending request or unclean session: $n"}
    }
    $mods=@(Get-ChildItem "$d\Addons\Mods" -Filter CS1Turbo.dll -File -Recurse)
    if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) {throw 'Ambiguous Turbo installation.'}
}
function Save-Baseline {
    $hashes=foreach($p in $files){
        $q=Join-Path $dir (Split-Path $p -Leaf)
        $h=Digest $p
        Copy-Item -LiteralPath $p -Destination $q
        Check-File $q $h
        $h
    }
    $hashes | Set-Content "$dir\hashes.txt" -Encoding ASCII
    if(Test-Path $pending){throw 'Pending recovery.'}
    "$id $(Digest "$dir\hashes.txt")" | Set-Content $pending -Encoding ASCII
}
function Restore-Baseline {
    Check-Closed
    $mark=(Get-Content $pending -Raw).Trim()
    if ($mark -notmatch '^([0-9a-f]{32}) ([0-9a-f]{64})$') {throw 'Invalid recovery journal.'}
    $folder=Join-Path $base $Matches[1]
    Check-File "$folder\hashes.txt" $Matches[2]
    $hashes=@(Get-Content "$folder\hashes.txt")
    if ($hashes.Count -ne $files.Count -or $hashes[0] -ne $stableHash) {throw 'Bad baseline.'}
    for($i=0;$i -lt $files.Count;$i++){
        Check-File (Join-Path $folder (Split-Path $files[$i] -Leaf)) $hashes[$i]
    }
    for($i=0;$i -lt $files.Count;$i++){
        $p=$files[$i]
        if (!(Test-Path -LiteralPath $p) -or (Digest $p) -ne $hashes[$i]){
            Copy-Item -LiteralPath (Join-Path $folder (Split-Path $p -Leaf)) -Destination $p -Force
        }
        Check-File $p $hashes[$i]
    }
    Write-Host 'Original DLL and settings restored and verified.' -ForegroundColor Green
}
function Parse-Num($v) {
    if ($null -eq $v -or "$v".Trim() -eq '') { return 0.0 }
    if ($v -is [double] -or $v -is [int] -or $v -is [decimal]) { return [double]$v }
    [double]::Parse("$v".Trim().Replace(',','.'), [cultureinfo]::InvariantCulture)
}
function Measure-Frames($rows,$label,[int]$targetSec=60) {
    $groups=@($rows | Group-Object SwapChainAddress | Sort-Object Count -Descending)
    if (!$groups.Count -or !$groups[0].Name -or ($groups.Count -gt 1 -and $groups[1].Count -gt 0.1*$groups[0].Count)) {throw "$label - ambiguous swap chains"}
    $values=New-Object 'System.Collections.Generic.List[double]'
    foreach($row in $groups[0].Group){
        $v=[double]::Parse($row.MsBetweenPresents,[cultureinfo]::InvariantCulture)
        if($v -gt 0 -and $v -lt 60000){$values.Add($v)}
    }
    $n=$values.Count
    $sum=($values | Measure-Object -Sum).Sum
    $minMs=($targetSec - 2) * 1000
    $maxMs=($targetSec + 2) * 1000
    if ($n -lt 100 -or $sum -lt $minMs -or $sum -gt $maxMs) {throw "$label - incomplete capture ($sum ms; expected $targetSec s)"}
    $values.Sort()
    function Low($q) {
        $k=[math]::Ceiling($n*$q);$t=0.0
        for($j=1;$j -le $k;$j++) {$t += $values[$n-$j]}
        [math]::Round(1000*$k/$t,2)
    }
    [pscustomobject]@{
        Run=$label;WindowSec=[math]::Round($sum/1000,1)
        FPS=[math]::Round(1000*$n/$sum,2);Low1=Low 0.01;Low01=Low 0.001
        P99ms=[math]::Round($values[[math]::Ceiling($n*0.99)-1],2)
        P999ms=[math]::Round($values[[math]::Ceiling($n*0.999)-1],2)
        Over33=@($values | Where-Object {$_ -gt (1000/30)}).Count
        Over50=@($values | Where-Object {$_ -gt 50}).Count
        Over100=@($values | Where-Object {$_ -gt 100}).Count
    }
}

if($SelfTest){
    $rows=1..3000 | ForEach-Object {[pscustomobject]@{SwapChainAddress='A';MsBetweenPresents='20.0'}}
    $r=Measure-Frames $rows 'syn60' 60
    if($r.FPS -ne 50 -or $r.WindowSec -ne 60){throw '60s metrics error'}
    if((Parse-Num '68,89') -ne 68.89){throw 'Parse-Num error'}
    Write-Host 'Synthetic checks passed.'
    return
}
if($Recover){
    if(!(Test-Path $pending)){Write-Host 'No recovery pending.';return}
    Restore-Baseline
    Remove-Item -LiteralPath $pending
    Check-Saves
    return
}
if(Test-Path $pending){throw 'Use -Recover before a new test.'}
$modeCount = @($PerfNoOverlay, $AllocProfile, $ExitCheck111 | Where-Object { $_ }).Count
if($modeCount -ne 1){
    throw 'Specify exactly one mode: -PerfNoOverlay, -AllocProfile, or -ExitCheck111.'
}

$targetDll = if($AllocProfile){$allocDll}elseif($ExitCheck111){$dll}else{$noOverlayDll}
$targetHash = if($AllocProfile){$allocHash}elseif($ExitCheck111){$stableHash}else{$noOverlayHash}
$targetVer = if($ExitCheck111){'1.1.1.0'}else{'1.2.2.0'}
$modeLabel = if($AllocProfile){'AllocProfile'}elseif($ExitCheck111){'ExitCheck111'}else{'V122_NoOverlay'}

$priorStable="$base\ef223ff1b4a6496ab2b3b780ed84fac3"
$priorClean="$base\ebd399bd09704e7b98a3254a3a712b49"
$priorGc121="$base\8b34f2a9d1e646d283b97f5f04a7ea73"
if($PerfNoOverlay){
    Check-File "$priorStable\Stable.csv" 'D1321A3C3E792659B55DE127D6A2455B5FAC465FA7D962660227DF00B316935D'
    Check-File "$priorClean\Clean120.csv" '554E13617F0B3CD1808011F73598A07FF30178E577E890F7F0EDF471931F94FB'
    Check-File "$priorGc121\GC121.csv" 'F97BD14298E8F37FFACCB8E0DAEFDCDD83C37125EA1AB7438A8400E424897DDD'
    $savedStable=Measure-Frames (Import-Csv "$priorStable\Stable.csv") 'Stable' 60
    $savedClean=Measure-Frames (Import-Csv "$priorClean\Clean120.csv") 'Clean120' 60
    $savedGc121=Measure-Frames (Import-Csv "$priorGc121\GC121.csv") 'GC121' 60
}

Check-Closed
Check-Saves
Confirm-Settings
Check-File $dll $stableHash
Check-File $targetDll $targetHash
Check-File $pm $pmHash
Check-File $cfg $cfgHash
[xml]$xml=Get-Content $cfg -Raw
$xml.TurboConfig.Profile='MaximumQuality'
$xml.TurboConfig.EnableVramSaver='false'
$xml.TurboConfig.EnableHighProcessPriority='true'
$xml.TurboConfig.EnableAdaptiveQuality='false'
$xml.TurboConfig.EnableDynamicResolution='false'
$xml.TurboConfig.EnableUiGcReduction='false'
$xml.TurboConfig.EnableTreeAtlasThrottle='false'
$xml.TurboConfig.EnableFastFrustumCull='false'
$xml.TurboConfig.ShowOverlay='false'
$xml.TurboConfig.ResolutionScale='1'
if($xml.TurboConfig.VisualPreset -ne 'CrispNordic'){throw 'Visual profile changed.'}
Write-Host "Preflight OK [$modeLabel]. ShowOverlay=false, PhaseA=OFF, LS=OFF, Autosave=OFF."
if(!$Run){Write-Host 'Read-only check. Live mode requires -Run -ConfirmSameScene.';return}
if(!$ConfirmSameScene){throw 'Confirm same mods, 1x, saved camera, 1080p and native graphics first.'}
if(!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Use elevated PowerShell as the same Windows user.'}
if(!(Get-Process steam -ErrorAction SilentlyContinue)){throw 'Start Steam normally first.'}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DiagWindow122 {
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint id);
 static uint Owner(IntPtr h){uint id;GetWindowThreadProcessId(h,out id);return id;}
 public static bool Active(uint id){return Owner(GetForegroundWindow())==id;}
}
'@
function Test-Game {
    if($proc.HasExited){throw "Cities stopped early. Exit $($proc.ExitCode)"}
    if(Get-Process LosslessScaling -ErrorAction SilentlyContinue){throw 'Lossless Scaling started during native test.'}
}
function Check-Log {
    $proc.Refresh()
    $lines=Get-Content -LiteralPath "$game\Cities_Data\output_log.txt"
    $assemblies=@($lines | Where-Object {$_ -match 'Assembly CS1Turbo, Version=.* loaded\.'})
    if($assemblies.Count -ne 1 -or !$assemblies[0].Contains("Version=$targetVer,")){throw "Expected exactly one loaded Turbo $targetVer"}
    if(!($lines -match 'Loaded simulation data from: AutoSave_Data')){throw 'Wrong save or loading incomplete.'}
    if($proc.PriorityClass -ne 'High'){throw "Expected High priority, got $($proc.PriorityClass)."}
}
function Launch-And-WaitLoad {
    Check-Closed; Check-Saves; Confirm-Settings
    Check-File $dll $stableHash; Check-File $targetDll $targetHash
    if(Test-Path -LiteralPath $allocSrc){Remove-Item -LiteralPath $allocSrc -Force -ErrorAction SilentlyContinue}
    if(!$ExitCheck111){
        Copy-Item -LiteralPath $targetDll -Destination $dll -Force
        Check-File $dll $targetHash
    }
    $xml.Save($cfg)
    $script:testHash=Digest $cfg
    Write-Host "`n$modeLabel - Launching Cities.exe directly (ShowOverlay=false, LS OFF)." -ForegroundColor Cyan
    [IO.File]::WriteAllText($reqPath, '{"scenario":"Diag122_AutoLoad","save":"AutoSave"}')
    $launchTime=(Get-Date).AddSeconds(-2)
    $script:proc=Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop','-force-d3d11' -PassThru
    $null=$proc.Handle
    Start-Sleep 2
    $script:logFile="$game\Cities_Data\output_log.txt"
    $deadline=(Get-Date).AddMinutes(8)
    $loadStarted=$false; $cityLoaded=$false
    Write-Host 'Waiting for MainMenu AutoContinue (~5s in menu; if needed click Continue Game once)...' -ForegroundColor Cyan
    while((Get-Date) -lt $deadline){
        Test-Game
        if((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).LastWriteTime -ge $launchTime){
            $raw=Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
            if($raw){
                if(!$loadStarted -and ($raw -match 'Loading simulation data from:' -or $raw -match 'Triggered MainMenu\.')){
                    $loadStarted=$true
                    Remove-Item -LiteralPath $reqPath -Force -ErrorAction SilentlyContinue
                    Write-Host 'AutoContinue triggered. Loading city...' -ForegroundColor Cyan
                }
                if($loadStarted -and $raw -match 'Loaded simulation data from: AutoSave_Data' -and $raw -match 'VisualEnhancer captured vanilla state'){
                    $cityLoaded=$true; break
                }
            }
        }
        Start-Sleep -Milliseconds 500
    }
    Remove-Item -LiteralPath $reqPath -Force -ErrorAction SilentlyContinue
    if(!$cityLoaded){throw 'Timed out waiting for city load.'}
    Start-Sleep 3
    if(![DiagWindow122]::Active($proc.Id)){
        Write-Host 'City loaded. Click into Cities window...' -ForegroundColor Yellow
        $fd=(Get-Date).AddSeconds(60)
        while(![DiagWindow122]::Active($proc.Id)){ Test-Game; if((Get-Date) -gt $fd){throw 'Focus timeout.'}; Start-Sleep -Milliseconds 200 }
    }
    Test-Game; Check-Log; Check-File $cfg $testHash
}

$id=[guid]::NewGuid().ToString('N')
$dir="$base\$id"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
Write-Host "Results and backup: $dir"
Save-Baseline
try {
    Launch-And-WaitLoad
    if($ExitCheck111){
        Write-Host 'Stable v1.1.1 loaded with identical launch/config conditions. Wait ~5s, then quit to desktop via the game menu WITHOUT saving.' -ForegroundColor Green
        [console]::Beep(1100,250);[console]::Beep(700,400)
        $proc.WaitForExit()
        $sessionLeft=Test-Path "$d\CS1Turbo\CS1Turbo_Session.state"
        "ExitCheck111 exit $($proc.ExitCode)" | Add-Content "$dir\exit.txt"
        $msg="EXIT_CHECK_V111: exit=$($proc.ExitCode) sessionStateLeft=$sessionLeft"
        $msg | Set-Content "$dir\stability.txt"
        Write-Host $msg -ForegroundColor Yellow
    } elseif($AllocProfile){
        Write-Host 'AllocProfiler v2 running: 5s warmup -> 15s PausedBase -> 10s A/B(NoWatchIt) -> 10s A/B(NoOtherUI) -> 20s Active 1x (~60s total). Keep Cities focused.' -ForegroundColor Cyan
        $dl=(Get-Date).AddSeconds(150)
        $done=$false
        while((Get-Date) -lt $dl){
            Test-Game
            $raw=Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
            if($raw -and $raw -match 'AllocProfile capture complete'){
                $done=$true; break
            }
            Start-Sleep -Milliseconds 500
        }
        if(!$done){throw 'Timed out waiting for AllocProfile capture complete.'}
        [console]::Beep(1100,250);[console]::Beep(700,400)
        Write-Host 'Done! Quit to desktop via game menu WITHOUT saving so AllocProfiler flushes CS1Turbo_AllocProfile.csv.' -ForegroundColor Green
        $proc.WaitForExit()
        "AllocProfile exit $($proc.ExitCode)" | Add-Content "$dir\exit.txt"
        $sessionLeft=Test-Path "$d\CS1Turbo\CS1Turbo_Session.state"
        if($null -eq $proc.ExitCode -or $proc.ExitCode -ne 0 -or $sessionLeft){
            $msg="STABILITY_ERROR: AllocProfile exit=$($proc.ExitCode) sessionStateLeft=$sessionLeft"
            $msg | Add-Content "$dir\stability.txt"
            Write-Warning "$msg (data preserved)."
        }
        if(Test-Path -LiteralPath $allocSrc){
            Copy-Item -LiteralPath $allocSrc -Destination "$dir\CS1Turbo_AllocProfile.csv" -Force
            Remove-Item -LiteralPath $allocSrc -Force -ErrorAction SilentlyContinue
            Write-Host "`n=== CS1Turbo_AllocProfile.csv ===" -ForegroundColor Cyan
            Get-Content -LiteralPath "$dir\CS1Turbo_AllocProfile.csv" | Out-Host
        } else {
            Write-Warning 'CS1Turbo_AllocProfile.csv was not written.'
        }
    } else {
        [console]::Beep(800,200)
        Write-Host '30s warmup, then 60s PresentMon capture (ShowOverlay=false, NO SpikeDiag). Keep Cities focused.' -ForegroundColor Cyan
        for($i=0;$i -lt 30;$i++){
            if(![DiagWindow122]::Active($proc.Id)){throw 'Focus lost during warmup.'}
            Start-Sleep 1
        }
        Test-Game
        $csv="$dir\V122_NoOverlay.csv"
        $argsPM="--session_name Diag122$id --process_name Cities.exe --v1_metrics --no_console_stats --timed 60 --terminate_after_timed --output_file " + [char]34 + $csv + [char]34
        [console]::Beep(1100,150)
        $cap=Start-Process -FilePath $pm -ArgumentList $argsPM -WindowStyle Hidden -PassThru -RedirectStandardError "$dir\V122_NoOverlay.err" -RedirectStandardOutput "$dir\V122_NoOverlay.out"
        $null=$cap.Handle
        $lost=$false
        $cd=(Get-Date).AddSeconds(85)
        while(!$cap.WaitForExit(250)){
            if(![DiagWindow122]::Active($proc.Id)){$lost=$true}
            if((Get-Date) -gt $cd){throw 'PresentMon timeout.'}
        }
        Test-Game; $cap.WaitForExit()
        if($lost){throw "Focus lost. Check $dir"}
        Check-File $cfg $testHash
        [console]::Beep(1100,250);[console]::Beep(700,400)
        Write-Host 'Done! Quit to desktop via game menu WITHOUT saving.' -ForegroundColor Green
        $data=Import-Csv $csv
        Check-File $dll $noOverlayHash
        $r=Measure-Frames @($data | Where-Object ProcessID -eq $proc.Id) 'V122_NoOverlay' 60
        @($savedStable,$savedClean,$savedGc121,$r) | Export-Csv "$dir\results.csv" -NoTypeInformation
        @($savedStable,$savedClean,$savedGc121,$r) | Format-Table -AutoSize
        $delta=foreach($name in 'FPS','Low1','Low01','P99ms','P999ms','Over33','Over50','Over100'){
            $s=Parse-Num $savedStable.$name; $g=Parse-Num $savedGc121.$name; $v=Parse-Num $r.$name
            [pscustomobject]@{Metric=$name;Stable=$s;GC121=$g;V122_NoOverlay=$v;DeltaVs121=[math]::Round($v-$g,2);DeltaVs111=[math]::Round($v-$s,2)}
        }
        $delta | Export-Csv "$dir\comparison.csv" -NoTypeInformation
        $delta | Format-Table -AutoSize
        $proc.WaitForExit()
        "V122_NoOverlay exit $($proc.ExitCode)" | Add-Content "$dir\exit.txt"
        $sessionLeft=Test-Path "$d\CS1Turbo\CS1Turbo_Session.state"
        if($null -eq $proc.ExitCode -or $proc.ExitCode -ne 0 -or $sessionLeft){
            $msg="STABILITY_ERROR: V122_NoOverlay exit=$($proc.ExitCode) sessionStateLeft=$sessionLeft"
            $msg | Add-Content "$dir\stability.txt"
            Write-Warning "$msg (data preserved)."
        }
    }
    Check-Saves
} catch {
    Write-Warning $_.Exception.Message
    throw
} finally {
    if(Get-Process Cities,LosslessScaling -ErrorAction SilentlyContinue){
        Write-Warning 'Close Cities WITHOUT saving and quit Lossless Scaling in the tray. Waiting to restore.'
    }
    while(Get-Process Cities,LosslessScaling -ErrorAction SilentlyContinue){ Start-Sleep 5 }
    if(Test-Path -LiteralPath $reqPath){Remove-Item -LiteralPath $reqPath -Force -ErrorAction SilentlyContinue}
    Restore-Baseline
    Remove-Item -LiteralPath $pending
    Check-Saves
    Write-Host "Save hashes OK. Results: $dir"
}
