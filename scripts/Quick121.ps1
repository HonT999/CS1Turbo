# Windows PowerShell 5.1. Run as the same Windows user. No game saves written by this script.
param([switch]$Run,[switch]$Recover,[switch]$SelfTest,[switch]$ConfirmSameScene,[switch]$LsCheck)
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
$candidate="$root\build\clean-120\build\CS1Turbo.dll"
$gcDll="$root\build\clean-121\GC_PERCENTILES-GC_SHADOWS-GC_LIGHTING\CS1Turbo.dll"
$gcHash='5888336DF0D706D26C88620B3176EB8A50824E6C742FEA62ED15262B4419D184'
$files=@($dll,$cfg,"$d\gameSettings.cgs","$d\userGameState.cgs","$d\continue_game.json","$d\content_load.json","$env:LOCALAPPDATA\Lossless Scaling\Settings.xml")
$stableHash='69CA22D2555082FB27212F9BBA430765F3B83B083A2C49FDFBEFE1DC7D9CACD5'
$newHash='19C571233C3FA64C9CC505DC8B890C50A4F528754E34F1336C8AAA278342A660'
$saveHash='66E635635E7F134D9BA4CB122E02D4EA7792292F8492A1090C8BA40FCAD6D719'
function Digest($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Check-File($p,$expected) { if ((Digest $p) -ne $expected) {throw "SHA256 mismatch: $p"} }
function Check-Saves {
    foreach ($n in 'AutoSave','CS1Turbo_Bench_Copy') {Check-File "$d\Saves\$n.crp" $saveHash}
}
function Check-Closed {
    if ($LsCheck) {
        if (Get-Process Cities -ErrorAction SilentlyContinue) {throw 'Close Cities first.'}
    } else {
        if (Get-Process Cities,LosslessScaling -ErrorAction SilentlyContinue) {throw 'Close Cities and Lossless Scaling (including tray) first.'}
    }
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
function Measure-Frames($rows,$label) {
    $groups=@($rows | Group-Object SwapChainAddress | Sort-Object Count -Descending)
    if (!$groups.Count -or !$groups[0].Name -or ($groups.Count -gt 1 -and $groups[1].Count -gt 0.1*$groups[0].Count)) {throw "$label - ambiguous swap chains"}
    $values=New-Object 'System.Collections.Generic.List[double]'
    foreach($row in $groups[0].Group){
        $v=[double]::Parse($row.MsBetweenPresents,[cultureinfo]::InvariantCulture)
        if($v -gt 0 -and $v -lt 60000){$values.Add($v)}
    }
    $n=$values.Count
    $sum=($values | Measure-Object -Sum).Sum
    if ($n -lt 100 -or $sum -lt 58000 -or $sum -gt 62000) {throw "$label - incomplete capture ($sum ms)"}
    $values.Sort()
    function Low($q) {
        $k=[math]::Ceiling($n*$q);$t=0.0
        for($j=1;$j -le $k;$j++) {$t += $values[$n-$j]}
        [math]::Round(1000*$k/$t,2)
    }
    [pscustomobject]@{Run=$label;FPS=[math]::Round(1000*$n/$sum,2);Low1=Low 0.01;Low01=Low 0.001
        P99ms=[math]::Round($values[[math]::Ceiling($n*0.99)-1],2)
        P999ms=[math]::Round($values[[math]::Ceiling($n*0.999)-1],2)
        Over33=@($values | Where-Object {$_ -gt (1000/30)}).Count
        Over50=@($values | Where-Object {$_ -gt 50}).Count
        Over100=@($values | Where-Object {$_ -gt 100}).Count}
}
function Parse-Num($v) {
    if ($null -eq $v -or "$v".Trim() -eq '') { return 0.0 }
    if ($v -is [double] -or $v -is [int] -or $v -is [decimal]) { return [double]$v }
    [double]::Parse("$v".Trim().Replace(',','.'), [cultureinfo]::InvariantCulture)
}
function Compare-Stages($rows){
    if(($rows.Run -join ',') -ne 'Stable,Clean120,GC121'){throw 'Missing stage'}
    foreach($name in 'FPS','Low1','Low01','P99ms','P999ms','Over33','Over50','Over100'){
        $a=Parse-Num $rows[0].$name
        $b=Parse-Num $rows[1].$name
        $c=Parse-Num $rows[2].$name
        [pscustomobject]@{Metric=$name;Stable=$a;Clean120=$b;GC121=$c
            SafetyDelta=[math]::Round($b-$a,2);GCDelta=[math]::Round($c-$b,2);TotalDelta=[math]::Round($c-$a,2)}
    }
}
if($SelfTest){
    $rows=1..3000 | ForEach-Object {[pscustomobject]@{SwapChainAddress='A';MsBetweenPresents='20.0'}}
    $r=Measure-Frames $rows 'synthetic'
    if($r.FPS -ne 50 -or $r.Low01 -ne 50 -or $r.Low1 -ne 50 -or $r.P999ms -ne 20){throw 'Metrics error'}
    $rows[2].MsBetweenPresents='140.0'
    $r=Measure-Frames $rows 'outlier'
    if($r.Over100 -ne 1 -or $r.Low01 -ne 16.67 -or $r.Low1 -ne 41.67){throw 'Tail error'}
    $deltas=@(Compare-Stages @([pscustomobject]@{Run='Stable';FPS=60},[pscustomobject]@{Run='Clean120';FPS=58},[pscustomobject]@{Run='GC121';FPS=61}))
    if($deltas[0].SafetyDelta -ne -2 -or $deltas[0].GCDelta -ne 3 -or $deltas[0].TotalDelta -ne 1){throw 'Stage comparison error'}
    $cz=@(Compare-Stages @([pscustomobject]@{Run='Stable';FPS='59,86';P99ms='20,98'},[pscustomobject]@{Run='Clean120';FPS='68,03';P99ms='18,56'},[pscustomobject]@{Run='GC121';FPS='68,89';P99ms='18,3'}))
    if($cz[0].TotalDelta -ne 9.03 -or $cz[3].TotalDelta -ne -2.68){throw 'Locale comma parse error'}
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
if (!$LsCheck) {
    $prior="$base\ef223ff1b4a6496ab2b3b780ed84fac3"
    $priorClean="$base\ebd399bd09704e7b98a3254a3a712b49"
    Check-File "$prior\Stable.csv" 'D1321A3C3E792659B55DE127D6A2455B5FAC465FA7D962660227DF00B316935D'
    Check-File "$priorClean\Clean120.csv" '554E13617F0B3CD1808011F73598A07FF30178E577E890F7F0EDF471931F94FB'
    $saved=Measure-Frames (Import-Csv "$prior\Stable.csv") 'Stable'
    $savedClean=Measure-Frames (Import-Csv "$priorClean\Clean120.csv") 'Clean120'
    $priorHashes=@(Get-Content "$prior\hashes.txt")
    for($i=0;$i -lt $files.Count;$i++){Check-File $files[$i] $priorHashes[$i]}
    Write-Warning 'Reusing verified Stable.csv and Clean120.csv. Running ONLY GC121 (all 3 GC flags ON), native 1x, 30s warmup + 60s capture.'
}
Check-Closed
Check-Saves
Confirm-Settings
Check-File $dll $stableHash
Check-File $candidate $newHash
Check-File $gcDll $gcHash
Check-File $pm 'DF2F30ECD51301276B29C625C0A1085D6AA6610D8FF8AB90E5CFAA9386BD7E01'
# This exact local Custom profile matches MaximumQuality + CrispNordic except VRAM Saver and priority.
Check-File $cfg 'E5F1231370C19C8A136821DE0B5AB3F838919DAD12496770DAC0BD8A67A8F83C'
[xml]$xml=Get-Content $cfg -Raw
$xml.TurboConfig.Profile='MaximumQuality'
$xml.TurboConfig.EnableVramSaver='false'
$xml.TurboConfig.EnableHighProcessPriority='true'
$xml.TurboConfig.EnableAdaptiveQuality='false'
$xml.TurboConfig.EnableDynamicResolution='false'
$xml.TurboConfig.ResolutionScale='1'
if($xml.TurboConfig.VisualPreset -ne 'CrispNordic'){throw 'Visual profile changed.'}
Write-Host 'Preflight OK. Continue Game = AutoSave / Frantawood (confirmed by operator). Autosave OFF.'
if(!$Run){Write-Host 'Read-only check. Live mode requires -Run -ConfirmSameScene.';return}
if(!$ConfirmSameScene){throw 'Confirm same mods, 1x, saved camera, 1080p and native graphics as stable first.'}
if(!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Use elevated PowerShell as the same Windows user.'}
if(!(Get-Process steam -ErrorAction SilentlyContinue)){throw 'Start Steam normally first.'}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class QuickWindow {
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint id);
 [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
 [DllImport("user32.dll")] static extern void mouse_event(uint flags,uint x,uint y,uint data,UIntPtr extra);
 [DllImport("user32.dll")] static extern bool GetCursorPos(out Point p);
 [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
 [StructLayout(LayoutKind.Sequential)] struct Point {public int x,y;}
 static uint Owner(IntPtr h){uint id;GetWindowThreadProcessId(h,out id);return id;}
 public static bool Active(uint id){return Owner(GetForegroundWindow())==id;}
 public static bool F8(){return GetAsyncKeyState(0x77)<0;}
 public static void Click(uint id){
    Point p;
    if(!GetCursorPos(out p)||!Active(id)||Owner(WindowFromPoint(p))!=id)throw new Exception("Mouse outside Cities");
    mouse_event(6,0,0,0,UIntPtr.Zero);
 }
}
'@
function Test-Game {
    if($proc.HasExited){throw "Cities stopped early. Exit $($proc.ExitCode)"}
    if(!$LsCheck -and (Get-Process LosslessScaling -ErrorAction SilentlyContinue)){throw 'Lossless Scaling restarted during the native test. Capture rejected.'}
}
function Wait-Key {
    $limit=(Get-Date).AddMinutes(15)
    while([QuickWindow]::F8()){Start-Sleep -Milliseconds 100}
    while((Get-Date) -lt $limit){
        if($proc.HasExited){throw 'Game closed before capture.'}
        if([QuickWindow]::Active($proc.Id) -and [QuickWindow]::F8()){return}
        Start-Sleep -Milliseconds 60
    }
    throw 'F8 timeout.'
}
function Check-Log {
    $proc.Refresh()
    $lines=Get-Content -LiteralPath "$game\Cities_Data\output_log.txt"
    $assemblies=@($lines | Where-Object {$_ -match 'Assembly CS1Turbo, Version=.* loaded\.'})
    if($assemblies.Count -ne 1 -or !$assemblies[0].Contains("Version=$version,")){throw "Expected exactly one loaded Turbo $version"}
    if(!($lines -match 'Loaded simulation data from: AutoSave_Data')){throw 'Wrong save or loading incomplete.'}
    if($proc.PriorityClass -ne 'High'){throw "Expected High priority, got $($proc.PriorityClass)."}
}
function Invoke-QuickRun($label,$version,$binary,$expectedHash) {
    Check-Closed
    Check-Saves
    Confirm-Settings
    Check-File $dll $stableHash
    Check-File $binary $expectedHash
    Copy-Item -LiteralPath $binary -Destination $dll -Force
    Check-File $dll $expectedHash
    $xml.Save($cfg)
    $testHash=Digest $cfg
    Write-Host "`n$label - Launching Cities.exe directly (auto Continue Game, no Paradox Launcher, no F8 needed)." -ForegroundColor Cyan
    [IO.File]::WriteAllText($reqPath, '{"scenario":"Quick121_AutoLoad","save":"AutoSave"}')
    $launchTime=(Get-Date).AddSeconds(-2)
    $proc=Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop','-force-d3d11' -PassThru
    $null=$proc.Handle
    Start-Sleep 2
    $cmd=(Get-CimInstance Win32_Process -Filter "ProcessId=$($proc.Id)").CommandLine
    if($cmd -notmatch '(?:^|\s)-noWorkshop(?:\s|$)' -or $cmd -notmatch '-force-d3d11'){throw 'Missing launch flags.'}
    Test-Game
    $logFile="$game\Cities_Data\output_log.txt"
    $deadline=(Get-Date).AddMinutes(8)
    $loadStarted=$false
    $cityLoaded=$false
    Write-Host 'Waiting for MainMenu AutoContinue (~5s in menu; if it does not click automatically, click Continue Game once). No F8 needed.' -ForegroundColor Cyan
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
                    $cityLoaded=$true
                    break
                }
            }
        }
        Start-Sleep -Milliseconds 500
    }
    Remove-Item -LiteralPath $reqPath -Force -ErrorAction SilentlyContinue
    if(!$cityLoaded){throw 'Timed out waiting for city to finish loading.'}
    Start-Sleep 3
    if(![QuickWindow]::Active($proc.Id)){
        Write-Host 'City loaded. Click into Cities window to start 30s warmup...' -ForegroundColor Yellow
        $focusDeadline=(Get-Date).AddSeconds(60)
        while(![QuickWindow]::Active($proc.Id)){
            Test-Game
            if((Get-Date) -gt $focusDeadline){throw 'Cities window was not focused.'}
            Start-Sleep -Milliseconds 200
        }
    }
    Test-Game
    Check-Log
    Check-File $cfg $testHash
    [console]::Beep(800,200)
    Write-Host '30s warmup, then 60s capture. Keep Cities focused.'
    for($i=0;$i -lt 30;$i++){
        if(![QuickWindow]::Active($proc.Id)){throw 'Focus lost during warmup.'}
        Start-Sleep 1
    }
    Test-Game
    $csv="$dir\$label.csv"
    $argsPM="--session_name Quick$id --process_name Cities.exe --v1_metrics --no_console_stats --timed 60 --terminate_after_timed --output_file " + [char]34 + $csv + [char]34
    [console]::Beep(1100,150)
    $cap=Start-Process -FilePath $pm -ArgumentList $argsPM -WindowStyle Hidden -PassThru -RedirectStandardError "$dir\$label.err" -RedirectStandardOutput "$dir\$label.out"
    # Keep a process handle alive before waiting (Windows PowerShell 5.1).
    $null=$cap.Handle
    $lost=$false
    $deadline=(Get-Date).AddSeconds(85)
    while(!$cap.WaitForExit(250)){
        if(![QuickWindow]::Active($proc.Id)){$lost=$true}
        if((Get-Date) -gt $deadline){throw 'PresentMon timeout.'}
    }
    Test-Game
    $cap.WaitForExit()
    if($lost){throw "Cities lost focus. Check $dir"}
    if($null -eq $cap.ExitCode){
        $out=Get-Content "$dir\$label.out" -Raw
        $err=Get-Content "$dir\$label.err" -Raw
        if($out -notmatch 'Stopped recording\.' -or ![string]::IsNullOrWhiteSpace($err)){throw "Unknown PresentMon status. Check $dir"}
        Write-Warning 'Missing PresentMon exit code. Checking CSV completeness.'
    } elseif($cap.ExitCode -ne 0){throw "PresentMon exit $($cap.ExitCode). Check $dir"}
    Check-File $cfg $testHash
    [console]::Beep(1100,250);[console]::Beep(700,400)
    Write-Host 'Done. Quit to desktop via the game menu WITHOUT saving. Close LS too.' -ForegroundColor Green
    $data=Import-Csv $csv
    if(!$data){throw 'Empty CSV'}
    Check-File $dll $expectedHash
    $r=Measure-Frames @($data | Where-Object ProcessID -eq $proc.Id) $label
    $r | Export-Csv "$dir\results.csv" -NoTypeInformation -Append
    $r | Format-Table -AutoSize | Out-Host
    $proc.WaitForExit()
    "$label exit $($proc.ExitCode)" | Add-Content "$dir\exit.txt"
    $sessionLeft=Test-Path "$d\CS1Turbo\CS1Turbo_Session.state"
    if($null -eq $proc.ExitCode -or $proc.ExitCode -ne 0 -or $sessionLeft){
        $msg="STABILITY_ERROR: $label exit=$($proc.ExitCode) sessionStateLeft=$sessionLeft"
        $msg | Add-Content "$dir\stability.txt"
        Write-Warning "$msg (measured data preserved; continuing to comparison and restore)."
    }
    Check-Saves
}
$id=[guid]::NewGuid().ToString('N')
$dir="$base\$id"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
Write-Host "Results and backup: $dir"
Save-Baseline
try {
    if($LsCheck){
        Write-Host 'LS CHECK MODE: Ensure Lossless Scaling is running and scaling Cities (1x, same camera). Note: PresentMon measures Cities.exe process cadence, not final FG display frames.' -ForegroundColor Yellow
        Invoke-QuickRun 'GC121_LS' '1.2.1.0' $gcDll $gcHash
    } else {
        @($saved, $savedClean) | Export-Csv "$dir\results.csv" -NoTypeInformation
        @(
            "Stable: $prior\Stable.csv (shutdown unverified; 3 timing gaps)"
            "Clean120: $priorClean\Clean120.csv (exit -1073741819; CS1Turbo_Session.state cleanly removed)"
        ) | Set-Content "$dir\reused.txt"
        Invoke-QuickRun 'GC121' '1.2.1.0' $gcDll $gcHash
        $result=Import-Csv "$dir\results.csv"
        $result | Format-Table -AutoSize
        $delta=Compare-Stages $result
        $delta | Export-Csv "$dir\comparison.csv" -NoTypeInformation
        $delta | Format-Table
    }
} catch {
    Write-Warning $_.Exception.Message
    throw
} finally {
    $waitProcs = if ($LsCheck) { @('Cities') } else { @('Cities','LosslessScaling') }
    if(Get-Process $waitProcs -ErrorAction SilentlyContinue){
        Write-Warning "Close $($waitProcs -join ' and ') WITHOUT saving. Waiting to restore."
    }
    while(Get-Process $waitProcs -ErrorAction SilentlyContinue){
        Start-Sleep 5
    }
    if(Test-Path -LiteralPath $reqPath){Remove-Item -LiteralPath $reqPath -Force -ErrorAction SilentlyContinue}
    Restore-Baseline
    Remove-Item -LiteralPath $pending
    Check-Saves
    Write-Host "Save hashes OK. Results: $dir"
}
