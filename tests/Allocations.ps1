# Run in Windows PowerShell after building the isolated off and enabled variants.
$ErrorActionPreference='Stop'
$root="$PSScriptRoot\..\build"
$Dll="$root\clean-121\GC_PERCENTILES-GC_SHADOWS-GC_LIGHTING\CS1Turbo.dll"
$m='C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach($n in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp'){[void][Reflection.Assembly]::LoadFrom("$m\$n.dll")}
$asm=[Reflection.Assembly]::LoadFrom((Resolve-Path $Dll).Path)
$ops=@{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {$op=$_.GetValue($null); $code=[int]$op.Value; if($code -lt 0){$code+=65536}; $ops[$code]=$op}
function Get-Allocations($name,$method){
 $t=$asm.GetType("CS1Turbo.$name",$true)
 $fn=$t.GetMethod($method,62)
 $bytes=$fn.GetMethodBody().GetILAsByteArray()
 for($i=0;$i -lt $bytes.Length;){
    $key=[int]$bytes[$i]; $i++
    if($key -eq 254){$key=65024+[int]$bytes[$i];$i++}
    $op=$ops[$key]
    if(!$op){throw "Invalid IL at $i"}
    if($op.Name -in 'newobj','newarr','box'){
        $member=$fn.Module.ResolveMember([BitConverter]::ToInt32($bytes,$i))
        "$method $($op.Name) $($member.DeclaringType) $member"
    }
    $len=switch($op.OperandType.ToString()){
        InlineNone {0}
        ShortInlineBrTarget {1}
        ShortInlineI {1}
        ShortInlineVar {1}
        InlineVar {2}
        InlineI8 {8}
        InlineR {8}
        InlineSwitch {4+4*[BitConverter]::ToInt32($bytes,$i)}
        default {4}
    }
    $i+=$len
 }
}

function Read-Build($path) {
    # Byte loads keep equal assembly identities separate for off / enabled comparisons.
    [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($path))
}
$enabled=$asm
$baseline=Read-Build "$root\clean-120\build\CS1Turbo.dll"
$off=Read-Build "$root\clean-121\off\CS1Turbo.dll"
if($baseline.GetName().Version.ToString() -ne '1.2.0.0' -or $enabled.GetName().Version.ToString() -ne '1.2.1.0'){throw 'Wrong build'}
foreach($key in 'Optimizations.GpuOptimizer/UpdatePerFrame','Optimizations.VisualEnhancer/UpdatePeriodic','Profiler/ComputePercentiles','Profiler/OnFrameUpdate'){
    $type,$method=$key.Split('/')
    $a=$baseline.GetType("CS1Turbo.$type").GetMethod($method,62).GetMethodBody()
    $b=$off.GetType("CS1Turbo.$type").GetMethod($method,62).GetMethodBody()
    if([Convert]::ToBase64String($a.GetILAsByteArray()) -cne [Convert]::ToBase64String($b.GetILAsByteArray())){
        throw "Disabled method IL changed: $key"
    }
}
Write-Output 'Disabled IL matches v1.2.0 byte-for-byte in all four methods.'
foreach($asm in $baseline,$off,$enabled){
    $shadow=@(Get-Allocations Optimizations.GpuOptimizer UpdatePerFrame)
    $light=@(Get-Allocations Optimizations.VisualEnhancer UpdatePeriodic)
    $frame=@(Get-Allocations Profiler OnFrameUpdate)
    if($frame.Count){throw "Frame allocation: $frame"}
    if($asm -eq $enabled){
        $inside=@(Get-Allocations Optimizations.GpuOptimizer ApplyFrameShadows
                  Get-Allocations Optimizations.VisualEnhancer RefreshLighting
                  Get-Allocations Profiler ComputeInto)
        if($shadow.Count+$light.Count+$inside.Count){throw "Unexpected IL: $shadow $light $inside"}
    } else {
        if($shadow.Count -ne 2 -or $light.Count -ne 2 -or !(Get-Allocations Profiler ComputePercentiles | Select-String newarr)){throw 'Baseline allocation sites changed'}
    }
}
Write-Output 'IL checked: baseline and off retain closure/delegate pairs; enabled has no direct newobj, newarr or box in six checked methods.'
$reference=$baseline.GetType('CS1Turbo.Profiler').GetMethod('ComputePercentiles',62)
$buffered=$enabled.GetType('CS1Turbo.Profiler').GetMethod('ComputeInto',62)
$export=$enabled.GetType('CS1Turbo.Profiler').GetMethod('ComputePercentiles',62)
$rng=[Random]::new(121)
$scratch=[single[]]::new(2048)
$cases=0
foreach($n in (2048,1,0,2,99,100,101,999,1000,1001,2047,2048,4000)+(1..32 | ForEach-Object {$rng.Next(1,2049)})){
    $source=[single[]]::new($n)
    for($i=0;$i -lt $n;$i++){$source[$i]=[single]($rng.Next(1,5000)/11.0)}
    $original=$source.Clone()
    $a=[object[]]@($source,$n,$null,$null,$null,$null,$null)
    $b=$a.Clone()
    $reference.Invoke($null,$a)
    $export.Invoke($null,$b)
    if($n -le 2048){
        $c=[object[]]@($source,$n,$scratch,$null,$null,$null,$null,$null)
        $buffered.Invoke($null,$c)
    }
    for($j=2;$j -lt 7;$j++){
        if($a[$j] -ne $b[$j] -or ($n -le 2048 -and $a[$j] -ne $c[$j+1])){throw "Mismatch count=$n index=$j"}
    }
    for($i=0;$i -lt $n;$i++){if($source[$i] -ne $original[$i]){throw 'Input mutated'}}
    $cases++
}
Write-Output "Percentile parity: $cases cases passed."
