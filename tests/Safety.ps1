# Run in a fresh PowerShell process after building with -NoDeploy.
param([string]$Dll = "$PSScriptRoot\..\build\CS1Turbo.dll")
$ErrorActionPreference = 'Stop'
$temp = Join-Path $env:TEMP ("turbo-test-" + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach ($name in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path $Dll).Path)
if ($asm.GetName().Version.ToString() -notin '1.2.0.0','1.2.1.0','1.2.2.0','1.2.3.0','1.2.4.0','1.3.0.0') { throw 'Unexpected build' }
$configType = $asm.GetType('CS1Turbo.TurboConfig',$true)
$xml = [Xml.Serialization.XmlSerializer]::new($configType)
$count = 0
foreach ($profile in [Enum]::GetValues($asm.GetType('CS1Turbo.TurboProfile'))) {
    foreach ($visual in [Enum]::GetValues($asm.GetType('CS1Turbo.Optimizations.VisualPreset'))) {
        $cfg = [Activator]::CreateInstance($configType)
        # Set the enum directly: ApplyProfile(Balanced) queries the Unity graphics device.
        $cfg.Profile = $profile
        $cfg.ApplyVisualPreset($visual)
        $writer = [IO.StringWriter]::new()
        $xml.Serialize($writer,$cfg)
        $copy = $xml.Deserialize([IO.StringReader]::new($writer.ToString()))
        $again = [IO.StringWriter]::new()
        $xml.Serialize($again,$copy)
        if ($writer.ToString() -cne $again.ToString()) { throw "XML mismatch $profile $visual" }
        $count++
    }
}
Write-Output "XML: $count round trips passed"
$type = $asm.GetType('CS1Turbo.Profiler', $true)
# Skip game-specific initialization. All test input stays in a private temp directory.
$prof = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($type)
$flags = [Reflection.BindingFlags]'NonPublic,Instance'
$path = Join-Path $temp 'sample.txt'
$type.GetField('_sidecarPath',$flags).SetValue($prof,$path)
$poll = $type.GetMethod('PollExternalTelemetry',$flags)
function Test-Sample([string]$line, [int]$age, [bool]$valid) {
    if ($line) {
        [IO.File]::WriteAllText($path,$line)
        [IO.File]::SetLastWriteTimeUtc($path,[DateTime]::UtcNow.AddSeconds(-$age))
    }
    $poll.Invoke($prof,@([single]1))
    $expected = @(13.5,38,61,3900,750)
    $i = 0
    foreach ($field in '_extCpuTotal','_extCpuMaxCore','_extGpu3D','_extVramDed','_extVramShared') {
        $want = if ($valid) { $expected[$i] } else { -1 }
        if ($type.GetField($field,$flags).GetValue($prof) -ne $want) { throw "$field failed: $line (age $age)" }
        $i++
    }
}
$good = '13.5,38,61,3900,750'
Test-Sample '' 0 $false
Test-Sample $good 0 $true
Test-Sample $good 30 $false
Test-Sample "638700000000000000,145,$good" 0 $false
Test-Sample '13.5,38,61,3900' 0 $false
Test-Sample '13.5,38,61,3900,NaN' 0 $false
Test-Sample '13.5,101,61,3900,750' 0 $false
Test-Sample '13.5,38,61,-1,750' 0 $false
Test-Sample $good 0 $true
Write-Output 'Telemetry: 9 cases passed'
& 'C:\Windows\Microsoft.NET\Framework64\v3.5\csc.exe' /nologo "/out:$temp\targets.exe" "$PSScriptRoot\TargetTests.cs" "$PSScriptRoot\..\src\Optimizations\DynamicResolution.cs"
if ($LASTEXITCODE) { throw 'Test compilation failed' }
& "$temp\targets.exe"
if ($LASTEXITCODE) { throw 'Target tests failed' }
Remove-Item -LiteralPath $path,"$temp\targets.exe"
Remove-Item -LiteralPath $temp
