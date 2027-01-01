# Offline regression checks for CS1 Turbo v1.4.1 hotfix (no game launch, no live deploy).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dllPath = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
if (-not (Test-Path -LiteralPath $dllPath)) { throw "Missing v1.4.1 build: $dllPath" }

$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach ($name in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}

$asm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dllPath))
$ver = $asm.GetName().Version.ToString()
if ($ver -ne '1.4.1.0') { throw "Expected 1.4.1.0, got $ver" }
Write-Output "Version: PASS ($ver)"

$cfgType = $asm.GetType('CS1Turbo.TurboConfig', $true)
$profileType = $asm.GetType('CS1Turbo.TurboProfile', $true)
$rtType = $asm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$sgType = $asm.GetType('CS1Turbo.SafetyGuard', $true)
$regType = $asm.GetType('CS1Turbo.Optimizations.ModCompatRegistry', $true)
$detType = $asm.GetType('CS1Turbo.Optimizations.CompatDetectionResult', $true)

# 1. OverrideExternalShadows default, Vanilla reset, XML roundtrip, FormatSummary
$cfg = [Activator]::CreateInstance($cfgType)
if ($cfg.OverrideExternalShadows -ne $false) { throw 'OverrideExternalShadows must default false' }
$cfg.OverrideExternalShadows = $true
$ser = New-Object System.Xml.Serialization.XmlSerializer($cfgType)
$sw = New-Object System.IO.StringWriter
$ser.Serialize($sw, $cfg)
$sr = New-Object System.IO.StringReader($sw.ToString())
$cfgRt = $ser.Deserialize($sr)
if ($cfgRt.OverrideExternalShadows -ne $true) { throw 'OverrideExternalShadows XML roundtrip failed' }

$det = [Activator]::CreateInstance($detType)
$det.AcmeDetected = $true
$summary = [string]$regType.GetMethod('FormatSummary').Invoke($null, @($cfg, $det))
if ($summary -notmatch 'Turbo Smart Shadows override') { throw "FormatSummary missing override note: $summary" }
$cfg.ApplyProfile([Enum]::Parse($profileType, 'Vanilla'))
if ($cfg.OverrideExternalShadows -ne $false) { throw 'Vanilla profile must reset OverrideExternalShadows' }
Write-Output "OverrideExternalShadows config & summary: PASS"

# 2. EnforceSafetyPolicy must NOT wipe user checkboxes on PreviousSessionUnclean or latched SafeMode when cfg.SafeMode=false
$enforce = $rtType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static')
$prevUncleanProp = $sgType.GetProperty('PreviousSessionUnclean', [Reflection.BindingFlags]'Public,Static')
$safeLatchField = $rtType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')

$prevUncleanProp.SetValue($null, $true, $null)
$safeLatchField.SetValue($null, $false)
$c1 = [Activator]::CreateInstance($cfgType)
$c1.SafeMode = $false
$c1.EnableTreeInstancer = $true
$c1.EnableBuildingPropsCache = $true
$enforce.Invoke($null, @($c1)) | Out-Null
if (-not $c1.EnableTreeInstancer -or -not $c1.EnableBuildingPropsCache) {
    throw 'EnforceSafetyPolicy wiped experimental checkboxes during PreviousSessionUnclean with SafeMode=false'
}

$prevUncleanProp.SetValue($null, $false, $null)
$safeLatchField.SetValue($null, $true)
$c2 = [Activator]::CreateInstance($cfgType)
$c2.SafeMode = $false
$c2.EnableTreeInstancer = $true
$enforce.Invoke($null, @($c2)) | Out-Null
if (-not $c2.EnableTreeInstancer) {
    throw 'EnforceSafetyPolicy wiped experimental checkbox when user unchecked SafeMode for next restart'
}

$c3 = [Activator]::CreateInstance($cfgType)
$c3.SafeMode = $true
$c3.EnableTreeInstancer = $true
$c3.EnableAdaptiveQuality = $true
$enforce.Invoke($null, @($c3)) | Out-Null
if ($c3.EnableTreeInstancer -or $c3.EnableAdaptiveQuality) {
    throw 'EnforceSafetyPolicy must still disable experimental & adaptive when cfg.SafeMode=true'
}
$safeLatchField.SetValue($null, $false)
Write-Output "EnforceSafetyPolicy persistence: PASS"

# 3. SafetyGuard.CheckPreviousUncleanShutdown clears stale CS1Turbo_Session.state
$sgSrc = [IO.File]::ReadAllText((Join-Path $root 'src\SafetyGuard.cs'))
if ($sgSrc -notmatch 'File\.Delete\(sessionPath\)') {
    throw 'SafetyGuard.CheckPreviousUncleanShutdown must delete stale CS1Turbo_Session.state'
}
$modSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Mod.cs'))
if ($modSrc -notmatch 'if \(Config\.Enabled && !SafeModeActive && !SafetyGuard\.PreviousSessionUnclean\)') {
    throw 'InstallHarmony must still skip experimental patches during PreviousSessionUnclean recovery session'
}
if ($modSrc -match 'CS1TurboRuntime\.ApplyAll\(\);\s*cfg\.Save\(\);') {
    throw 'OnSettingsUI checkboxes must call cfg.Save() before CS1TurboRuntime.ApplyAll()'
}
Write-Output "SafetyGuard & OnSettingsUI ordering: PASS"

# 4. IL audit: ApplyFrameShadows ignores Adaptive locks; AdaptiveQualityEngine still checks them; 0 allocs in UpdatePerFrame/ApplyFrameShadows
$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}
function Inspect-Method([string]$typeName, [string]$methodName) {
    $t = $asm.GetType($typeName, $true)
    $m = $t.GetMethod($methodName, [Reflection.BindingFlags]'Public,NonPublic,Instance,Static')
    if (-not $m) { throw "Missing $typeName.$methodName" }
    $bytes = $m.GetMethodBody().GetILAsByteArray()
    $allocs = @()
    $fields = @()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if ($op.Name -in 'newobj','newarr','box') { $allocs += $op.Name }
        if ($op.Name -in 'ldfld','stfld') {
            $f = $m.Module.ResolveField([BitConverter]::ToInt32($bytes, $i))
            if ($f) { $fields += $f.Name }
        }
        $len = switch ($op.OperandType.ToString()) {
            InlineNone { 0 }
            ShortInlineBrTarget { 1 }
            ShortInlineI { 1 }
            ShortInlineVar { 1 }
            InlineVar { 2 }
            InlineI8 { 8 }
            InlineR { 8 }
            InlineSwitch { 4 + 4 * [BitConverter]::ToInt32($bytes, $i) }
            default { 4 }
        }
        $i += $len
    }
    return [pscustomobject]@{ Allocs = $allocs; Fields = $fields }
}

$upd = Inspect-Method 'CS1Turbo.Optimizations.GpuOptimizer' 'UpdatePerFrame'
$app = Inspect-Method 'CS1Turbo.Optimizations.GpuOptimizer' 'ApplyFrameShadows'
if ($upd.Allocs.Count -ne 0 -or $app.Allocs.Count -ne 0) {
    throw "Hot path allocations found: UpdatePerFrame=$($upd.Allocs -join ',') ApplyFrameShadows=$($app.Allocs -join ',')"
}
if ($app.Fields -contains 'LockShadowDistance' -or $app.Fields -contains 'LockShadowQuality') {
    throw 'ApplyFrameShadows must not freeze manual Smart Shadows via Adaptive Lock* flags'
}
$adpSrc = [IO.File]::ReadAllText((Join-Path $root 'src\AdaptiveQualityEngine.cs'))
if ($adpSrc -notmatch 'LockShadowDistance' -or $adpSrc -notmatch 'LockShadowQuality') {
    throw 'AdaptiveQualityEngine must still honor LockShadowDistance and LockShadowQuality'
}
Write-Output "Shadow locks & zero-alloc IL audit: PASS"
Write-Output "ALL V1.4.1 HOTFIX CHECKS PASSED."
