# Offline verification for v1.2.4 hotfix Release Candidate (no game launch, no live deploy).
# Only in-memory objects and XML strings are mutated. Never call Config.Load/Save,
# plugin scanning, runtime initialization, or Unity native getters.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dllPath = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
if (-not (Test-Path -LiteralPath $dllPath)) { throw "Missing RC build: $dllPath" }

$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach ($name in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}

$rc = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dllPath))
$ver = $rc.GetName().Version.ToString()
if ($ver -notin '1.2.4.0','1.3.0.0','1.4.0.0','1.4.1.0') { throw "Expected version 1.2.4.0, 1.3.0.0, 1.4.0.0 or 1.4.1.0, got $ver" }
Write-Output "Version: PASS ($ver)"

# 1. Zero direct allocations in all 6 verified hot methods
$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}
function Get-Allocs([string]$typeName, [string]$methodName) {
    $t = $rc.GetType("CS1Turbo.$typeName", $true)
    $fns = @($t.GetMethods(62) | Where-Object { $_.Name -eq $methodName })
    if ($fns.Count -eq 0) { throw "Method not found: $typeName.$methodName" }
    foreach ($fn in $fns) {
        $bytes = $fn.GetMethodBody().GetILAsByteArray()
        for ($i = 0; $i -lt $bytes.Length;) {
            $key = [int]$bytes[$i]; $i++
            if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
            $op = $ops[$key]
            if (!$op) { throw "Invalid IL opcode at $i in $typeName.$methodName" }
            if ($op.Name -in 'newobj','newarr','box') {
                $member = $fn.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
                "$typeName.$methodName $($op.Name) $($member.DeclaringType).$($member.Name)"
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
    }
}
$foundAllocs = @(
    Get-Allocs 'Optimizations.GpuOptimizer' 'UpdatePerFrame'
    Get-Allocs 'Optimizations.GpuOptimizer' 'ApplyFrameShadows'
    Get-Allocs 'Optimizations.VisualEnhancer' 'UpdatePeriodic'
    Get-Allocs 'Optimizations.VisualEnhancer' 'RefreshLighting'
    Get-Allocs 'Profiler' 'OnFrameUpdate'
    Get-Allocs 'Profiler' 'ComputeInto'
)
if ($foundAllocs.Count -ne 0) { throw "Unexpected allocations in RC hot methods: $($foundAllocs -join '; ')" }
Write-Output 'Hot-method IL check: PASS (0 newobj/newarr/box across all 6 integrated methods).'

# 2. Percentile parity: ComputeInto vs ComputePercentiles across 45 cases
$profType = $rc.GetType('CS1Turbo.Profiler', $true)
$buffered = $profType.GetMethod('ComputeInto', 62)
$export = $profType.GetMethod('ComputePercentiles', 62)
$rng = [Random]::new(123)
$scratch = [single[]]::new(4000)
$cases = 0
foreach ($n in (0,1,2,99,100,101,999,1000,1001,2047,2048,4000) + (1..33 | ForEach-Object { $rng.Next(1, 2049) })) {
    $source = [single[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) { $source[$i] = [single]($rng.Next(1, 5000) / 11.0) }
    $orig = $source.Clone()
    $a = [object[]]@($source, $n, $null, $null, $null, $null, $null)
    $export.Invoke($null, $a)
    for ($i = 0; $i -lt $n; $i++) { if ($source[$i] -ne $orig[$i]) { throw "Export input mutated n=$n" } }
    if ($n -le $scratch.Length) {
        $b = [object[]]@($source, $n, $scratch, $null, $null, $null, $null, $null)
        $buffered.Invoke($null, $b)
        for ($j = 2; $j -lt 7; $j++) {
            if ($a[$j] -ne $b[$j + 1]) { throw "Parity mismatch n=$n idx=$j" }
        }
    }
    for ($i = 0; $i -lt $n; $i++) { if ($source[$i] -ne $orig[$i]) { throw "Input mutated n=$n" } }
    $cases++
}
Write-Output "Percentile parity: PASS ($cases cases, input immutable)."

# 3. GUI isolation & Win32 WorkingSet fast path
$flags = [Reflection.BindingFlags]'Public,NonPublic,Instance'
$mainBhv = $rc.GetType('CS1Turbo.CS1TurboBehaviour', $true)
$guiBhv = $rc.GetType('CS1Turbo.CS1TurboGuiBehaviour', $true)
if ($null -ne $mainBhv.GetMethod('OnGUI', $flags)) { throw 'CS1TurboBehaviour must not define OnGUI.' }
if ($null -eq $guiBhv.GetMethod('OnGUI', $flags)) { throw 'CS1TurboGuiBehaviour missing OnGUI.' }
$prof = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($profType)
$ws = [single]$profType.GetMethod('ReadWorkingSetMB', $flags).Invoke($prof, @())
if ($ws -le 0 -or $null -ne $profType.GetField('_selfProc', $flags).GetValue($prof)) { throw "Win32 WorkingSet check failed: ws=$ws" }
Write-Output "GUI isolation & Win32 WorkingSet: PASS ($([math]::Round($ws,1)) MB, _selfProc=null)."

# 4. Diagnostics strictly excluded from standard RC build
if ($null -ne $profType.GetMethod('FlushSpikeDiagnostics', $flags)) { throw 'SpikeDiag leaked into standard RC build.' }
if ($null -ne $rc.GetType('CS1Turbo.AllocProfiler', $false)) { throw 'AllocProfiler leaked into standard RC build.' }
Write-Output 'Diagnostic exclusion: PASS (SpikeDiag and AllocProfiler absent).'

# 5. Experimental Phase A flags default to false
$cfgType = $rc.GetType('CS1Turbo.TurboConfig', $true)
$cfg = [Activator]::CreateInstance($cfgType)
foreach ($prop in 'EnableUiGcReduction','EnableFastFrustumCull','EnableTreeAtlasThrottle') {
    $val = $cfgType.GetField($prop).GetValue($cfg)
    if ($val -ne $false) { throw "$prop defaulted to $val instead of false." }
}
Write-Output 'Phase A defaults: PASS (all false).'

# Continue independent policy checks after a failure so every requested area is reported.
$failures = [Collections.Generic.List[string]]::new()
function Test-Check([string]$checkName, [scriptblock]$body) {
    try { & $body; Write-Output "${checkName}: PASS." }
    catch {
        if ($checkName -like 'Golden rollback GPU*') { Write-Output $_.Exception.ToString() }
        $ex = $_.Exception
        while ($null -ne $ex.InnerException) { $ex = $ex.InnerException }
        $message = "${checkName}: FAIL ($($ex.Message))"
        $failures.Add($message)
        Write-Output $message
    }
}
function Assert-Equal($actual, $expected, [string]$label) {
    if (-not [object]::Equals($actual, $expected)) { throw "$label expected=$expected actual=$actual" }
}
function Assert-Fields($obj, [hashtable]$expected, [string]$label) {
    foreach ($name in ($expected.Keys | Sort-Object)) {
        Assert-Equal ($obj.GetType().GetField($name).GetValue($obj)) $expected[$name] "$label.$name"
    }
}
function New-Config { [Activator]::CreateInstance($cfgType) }
$publicFields = $cfgType.GetFields([Reflection.BindingFlags]'Public,Instance')
function Assert-ConfigParity($actual, $expected, [string]$label) {
    foreach ($field in $publicFields) {
        Assert-Equal ($field.GetValue($actual)) ($field.GetValue($expected)) "$label.$($field.Name)"
    }
}
function Copy-Config($source) {
    $copy = New-Config
    foreach ($field in $publicFields) { $field.SetValue($copy, $field.GetValue($source)) }
    return $copy
}
$profileType = $rc.GetType('CS1Turbo.TurboProfile', $true)
$visualType = $rc.GetType('CS1Turbo.Optimizations.VisualPreset', $true)
function Set-Profile($cfg, [string]$name) { $cfg.ApplyProfile([Enum]::Parse($profileType, $name)) }
$registry = $rc.GetType('CS1Turbo.Optimizations.ModCompatRegistry', $true)
$detType = $rc.GetType('CS1Turbo.Optimizations.CompatDetectionResult', $true)
$domains = @('Lighting','ShadowLighting','LodVisibility','PropVisibility','FarClip','ShadowDistance','DynRes','MoreFps','Mcsb')
function Assert-Domains($cfg, $det, [string[]]$owned, [string]$label) {
    foreach ($domain in $domains) {
        $actual = $registry.GetMethod("Is${domain}OwnedExternally").Invoke($null, @($cfg,$det))
        Assert-Equal $actual ([bool]($domain -in $owned)) "$label.$domain"
    }
}

# 6. Every identity checks ALL detection flags and ALL domains, including negatives.
$identities = @(
    @{ Id='RenderIt Render It!'; Flag='RenderItDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance') }
    @{ Id='RenderItPlus Render It! Plus'; Flag='RenderItPlusDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance','DynRes') }
    @{ Id='VisibilityControl Visibility Control'; Flag='VisibilityControlDetected'; Own=@('LodVisibility','PropVisibility','ShadowDistance') }
    @{ Id='PropControl Prop Control'; Flag='PropControlDetected'; Own=@('PropVisibility') }
    @{ Id='TrueLodToggler Ultimate Level Of Detail'; Flag='UlodDetected'; Own=@('LodVisibility','PropVisibility','ShadowDistance') }
    @{ Id='TrueLodToggler com.ex409phoenix.ulod'; Flag='UlodDetected'; Own=@('LodVisibility','PropVisibility','ShadowDistance') }
    @{ Id='DynamicResolution 812713438'; Flag='DynamicResModDetected'; Own=@('DynRes') }
    @{ Id='DynamicResolution 406629464'; Flag='DynamicResModDetected'; Own=@('DynRes') }
    @{ Id='ThemeMixer Theme Mixer 2.5'; Flag='ThemeMixerDetected'; Own=@('Lighting') }
    @{ Id='LightAndShade Light and Shade 0.1.7'; Flag='LightAndShadeDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance') }
    @{ Id='Lumina'; Flag='OtherLightingModDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance') }
    @{ Id='Relight'; Flag='OtherLightingModDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance') }
    @{ Id='DaylightClassic'; Flag='OtherLightingModDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance') }
    @{ Id='SofterShadows'; Flag='OtherLightingModDetected'; Own=@('Lighting','ShadowLighting','ShadowDistance') }
    @{ Id='ACME ACME, A Camera Mod com.github.algernon-A.csl.cam'; Flag='AcmeDetected'; Own=@('FarClip','ShadowDistance') }
    @{ Id='PlacementMod'; Flag=''; Own=@() }
    @{ Id='FPS_Booster 2105755179'; Flag='FpsBoosterDetected'; Own=@() }
    @{ Id='MoreFPS'; Flag='MoreFpsDetected'; Own=@('MoreFps') }
    @{ Id='MultiCoreSimulationBoost 3850568136'; Flag='McsbDetected'; Own=@('Mcsb') }
    @{ Id='CS1Turbo DynamicResolution MoreFPS MultiCoreSimulationBoost RenderIt'; Flag=''; Own=@() }
)
foreach ($case in $identities) {
    Test-Check "Compat identity [$($case.Id)]" {
        $det = [Activator]::CreateInstance($detType)
        $registry.GetMethod('DetectIdentity').Invoke($null, @($case.Id,$det))
        foreach ($field in $detType.GetFields([Reflection.BindingFlags]'Public,Instance')) {
            Assert-Equal ($field.GetValue($det)) ([bool]($field.Name -eq $case.Flag)) "$($case.Id).$($field.Name)"
        }
        $cfg = New-Config
        Assert-Domains $cfg $det $case.Own $case.Id
        if ($case.Flag -eq 'FpsBoosterDetected') {
            $summary = $registry.GetMethod('FormatSummary').Invoke($null, @($cfg,$det))
            if (-not $summary.Contains('FPS Booster compatible')) { throw "Missing FPS Booster compatibility summary: $summary" }
        }
        $cfg.AutoDetectCompatMods = $false
        Assert-Domains $cfg $det @() "AutoDetect=false [$($case.Id)]"
    }
}
$manual = @{
    CompatRenderIt=@('Lighting','ShadowLighting','ShadowDistance','DynRes')
    CompatThemeMixer=@('Lighting')
    CompatLightAndShade=@('Lighting','ShadowLighting','ShadowDistance')
    CompatUlod=@('LodVisibility','PropVisibility','ShadowDistance')
    CompatVisibilityControl=@('LodVisibility','PropVisibility','ShadowDistance')
    CompatPropControl=@('PropVisibility')
    CompatAcme=@('FarClip','ShadowDistance')
    CompatDynamicResolution=@('DynRes')
    CompatMoreFps=@('MoreFps')
    CompatMcsb=@('Mcsb')
}
Test-Check 'Compat manual override coverage' {
    $actualManual = @($publicFields | Where-Object { $_.Name -like 'Compat*' } | ForEach-Object { $_.Name } | Sort-Object)
    Assert-Equal ($actualManual -join ',') (($manual.Keys | Sort-Object) -join ',') 'Manual override fields'
}
foreach ($name in ($manual.Keys | Sort-Object)) {
    Test-Check "Compat manual override [$name]" {
        foreach ($withDetection in $false,$true) {
            $cfg = New-Config
            $cfg.AutoDetectCompatMods = $false
            $cfgType.GetField($name).SetValue($cfg, $true)
            $det = [Activator]::CreateInstance($detType)
            if ($withDetection) {
                foreach ($field in $detType.GetFields([Reflection.BindingFlags]'Public,Instance')) { $field.SetValue($det, $true) }
            }
            Assert-Domains $cfg $det $manual[$name] $name
        }
    }
}

# 7. Presets: seed opposite toggle values to prove the preset actually resets them.
$offByDefault = @{
    EnableVramSaver=$false; EnableDynamicResolution=$false
    EnableHighProcessPriority=$false; EnableAdaptiveQuality=$false
}
Test-Check 'Preset enum (5 profiles)' {
    Assert-Equal (([Enum]::GetNames($profileType)) -join ',') 'Vanilla,MaximumQuality,Balanced,MaximumPerformance,Custom' 'Profiles'
}
Test-Check 'Preset Vanilla' {
    $cfg = New-Config
    # Draw-call profiling is instrumentation, not an optimization/visual mutation.
    $toggles = @($publicFields | Where-Object { $_.FieldType -eq [bool] -and
        ($_.Name -match '^(Enable|Disable|CapShadow)' -and $_.Name -ne 'EnableDrawCallProfiler') })
    foreach ($field in $toggles) { $field.SetValue($cfg, $true) }
    $cfg.ApplyVisualPreset([Enum]::Parse($visualType,'GoldenHour'))
    $cfg.ResolutionScale = [single]0.8
    Set-Profile $cfg 'Vanilla'
    Assert-Fields $cfg @{ Enabled=$false; ResolutionScale=[single]1; VisualPreset=[Enum]::Parse($visualType,'Vanilla') } 'Vanilla'
    foreach ($field in $toggles) { Assert-Equal ($field.GetValue($cfg)) $false "Vanilla.$($field.Name)" }
}
Test-Check 'Preset MaximumQuality' {
    $cfg = New-Config
    $zeroCompromise = @('EnableSmartShadows','CapShadowResolutionHigh','EnablePixelLightTuning',
        'DisableRealtimeReflectionProbes','DisableSoftVegetation','EnableVramSaver','EnableLayerCulling',
        'EnableFarClipTrim','EnableLodTuning','EnablePostFxTrim','EnableDynamicResolution',
        'EnableAdaptiveQuality','EnableHighProcessPriority','DisableTiltShift','DisableFilmGrain','DisableSoftParticles')
    foreach ($name in $zeroCompromise) { $cfgType.GetField($name).SetValue($cfg, $true) }
    Set-Profile $cfg 'MaximumQuality'
    foreach ($name in $zeroCompromise) { Assert-Equal ($cfgType.GetField($name).GetValue($cfg)) $false "MaximumQuality.$name" }
    Assert-Fields $cfg @{ Enabled=$true; ShadowCascades=4; UnityLodBias=[single]2 } 'MaximumQuality'
    foreach ($field in ($publicFields | Where-Object { $_.Name -match 'LodMultiplier$|^PropMaxDistanceMultiplier$' })) {
        Assert-Equal ($field.GetValue($cfg)) ([single]1) "MaximumQuality.$($field.Name)"
    }
}
Test-Check "Preset Balanced (all $($publicFields.Count) public fields)" {
    $initial = New-Config
    $balanced = New-Config
    Set-Profile $balanced 'Balanced'
    Assert-ConfigParity $balanced $initial 'Balanced initializer parity'
    Assert-Fields $balanced $offByDefault 'Balanced'
}
Test-Check 'Preset MaximumPerformance' {
    $cfg = New-Config
    foreach ($name in $offByDefault.Keys) { $cfgType.GetField($name).SetValue($cfg, $true) }
    Set-Profile $cfg 'MaximumPerformance'
    Assert-Fields $cfg $offByDefault 'MaximumPerformance'
    Assert-Fields $cfg @{ Enabled=$true; ShadowBaseDistance=[single]400 } 'MaximumPerformance'
    if ($cfg.PropCullDistance -lt 550 -or $cfg.PropMaxDistanceMultiplier -lt [single]0.85) { throw 'MaximumPerformance exceeds prop visibility compromise limits.' }
}
Test-Check 'Preset Custom (preservation and clamps)' {
    $cfg = New-Config
    # Modify every writable field, then compare against the same object only clamped.
    foreach ($field in $publicFields) {
        $old = $field.GetValue($cfg)
        if ($field.FieldType -eq [bool]) { $field.SetValue($cfg, (-not $old)) }
        elseif ($field.FieldType -eq [single]) { $field.SetValue($cfg, [single]($old * 0.9 + 0.1)) }
        elseif ($field.FieldType -eq [int]) { $field.SetValue($cfg, [int]($old + 1)) }
        elseif ($field.FieldType -eq [string]) { $field.SetValue($cfg, 'custom-test') }
    }
    $cfg.ApplyVisualPreset([Enum]::Parse($visualType,'CrispNordic'))
    $cfg.PropCullDistance = [single]0
    $cfg.Profile = [Enum]::Parse($profileType,'Custom')
    $expected = Copy-Config $cfg
    $expected.Clamp()
    Set-Profile $cfg 'Custom'
    Assert-ConfigParity $cfg $expected 'Custom preservation'
    Assert-Equal $cfg.PropCullDistance ([single]350) 'Custom clamp'
}
Test-Check 'Preset switches preserve VisualPreset' {
    foreach ($visual in [Enum]::GetValues($visualType)) {
        $cfg = New-Config
        $cfg.ApplyVisualPreset($visual)
        foreach ($from in 'MaximumQuality','Balanced','MaximumPerformance') {
            foreach ($to in 'MaximumQuality','Balanced','MaximumPerformance') {
                Set-Profile $cfg $from
                Set-Profile $cfg $to
                Assert-Equal $cfg.VisualPreset $visual "$from -> $to visual"
            }
        }
    }
}

# 8. XML uses the production serializer, entirely in memory. An invalid enum must
# not be silently replaced by the test: report its failure before separate valid-XML checks.
$serializer = [Xml.Serialization.XmlSerializer]::new($cfgType)
$legacyXml = '<TurboConfig><PropCullDistance>0</PropCullDistance><CitizenCullDistance>-10</CitizenCullDistance><VehicleCullDistance>50</VehicleCullDistance><AdaptiveDowngradeMargin>-5</AdaptiveDowngradeMargin><TelemetryPollIntervalSec>0</TelemetryPollIntervalSec><Profile>99</Profile></TurboConfig>'
function Assert-LegacyConfig($cfg) {
    $cfg.MigrateIfNeeded()
    $cfg.Clamp()
    Assert-Fields $cfg @{
        ConfigVersion=4; PropMaxDistanceMultiplier=[single]1; PropCullDistance=[single]350
        CitizenCullDistance=[single]120; VehicleCullDistance=[single]400
        AdaptiveDowngradeMargin=[single]1; TelemetryPollIntervalSec=[single]0.25
        Profile=[Enum]::Parse($profileType,'Balanced')
        EnableVramSaver=$false; EnableDynamicResolution=$false; EnableHighProcessPriority=$false
        CompatRenderIt=$false; CompatLightAndShade=$false; CompatPropControl=$false; CompatVisibilityControl=$false; CompatAcme=$false
    } 'Legacy migration'
    $writer = [IO.StringWriter]::new()
    try { $serializer.Serialize($writer, $cfg); $text = $writer.ToString() } finally { $writer.Dispose() }
    $reader = [IO.StringReader]::new($text)
    try { $copy = $serializer.Deserialize($reader) } finally { $reader.Dispose() }
    Assert-ConfigParity $copy $cfg 'Legacy XML round-trip'
}
Test-Check 'Legacy XML invalid Profile=99 rejected safely by XmlSerializer' {
    $threw = $false
    $reader = [IO.StringReader]::new($legacyXml)
    try { [void]$serializer.Deserialize($reader) }
    catch [InvalidOperationException] { $threw = $true }
    finally { $reader.Dispose() }
    if (-not $threw) { throw 'Expected XmlSerializer to reject invalid enum value 99.' }
}
Test-Check 'Legacy XML missing fields, clamps and round-trip (valid enum)' {
    $reader = [IO.StringReader]::new($legacyXml.Replace('<Profile>99</Profile>', '<Profile>Balanced</Profile>'))
    try { $cfg = $serializer.Deserialize($reader) } finally { $reader.Dispose() }
    Assert-LegacyConfig $cfg
}
Test-Check 'Legacy version 3 in-memory invalid enum migration' {
    $cfg = New-Config
    $cfg.ConfigVersion = 3
    $cfg.Profile = [Enum]::ToObject($profileType, 99)
    $cfg.PropMaxDistanceMultiplier = [single]0
    $cfg.PropCullDistance = [single]0
    $cfg.CitizenCullDistance = [single](-10)
    $cfg.VehicleCullDistance = [single]50
    $cfg.AdaptiveDowngradeMargin = [single](-5)
    $cfg.TelemetryPollIntervalSec = [single]0
    Assert-LegacyConfig $cfg
}

# 9. Pure hysteresis boundaries and reflection-only adaptive ownership checks.
$adaptiveType = $rc.GetType('CS1Turbo.AdaptiveQualityEngine', $true)
$gpuType = $rc.GetType('CS1Turbo.Optimizations.GpuOptimizer', $true)
Test-Check 'Adaptive hysteresis (11 cases)' {
    $method = $adaptiveType.GetMethod('StepHysteresis')
    foreach ($row in @(
        @(0,70,1), @(6,70,6), @(3,70,4), @(3,71,3), @(3,75,3),
        @(3,81,3), @(3,82,2), @(0,82,0), @(6,82,5), @(0,71,0), @(6,81,6)
    )) {
        $actual = $method.Invoke($null, @([int]$row[0],[single]$row[1],[single]75,[single]4,[single]6))
        Assert-Equal $actual ([int]$row[2]) "Hysteresis step=$($row[0]) fps=$($row[1])"
    }
}
function New-TestGpu {
    # Fresh managed constructor initializes collections; it does not scan mods or capture Unity state.
    return [Activator]::CreateInstance($gpuType)
}
Test-Check 'Adaptive external ownership preserves overrides' {
    $cfg = New-Config
    $cfg.Enabled = $false # Prevent ApplyStaticSettings from touching Unity native state.
    $gpu = New-TestGpu
    $det = $gpuType.GetField('_compat', $flags).GetValue($gpu)
    $det.RenderItDetected = $true
    $det.UlodDetected = $true
    $gpu.AdaptiveShadowDistMult = [single]0.93
    $gpu.AdaptiveLodMult = [single]0.94
    $gpu.AdaptiveShadowCascadesOverride = 4
    $engine = [Activator]::CreateInstance($adaptiveType)
    $adaptiveType.GetMethod('ApplyStep').Invoke($engine, @([int]6,$cfg,$gpu,$null))
    $actual = '{0},{1},{2}' -f $gpu.AdaptiveShadowDistMult,$gpu.AdaptiveLodMult,$gpu.AdaptiveShadowCascadesOverride
    if ($gpu.AdaptiveShadowDistMult -ne [single]0.93 -or $gpu.AdaptiveLodMult -ne [single]0.94 -or $gpu.AdaptiveShadowCascadesOverride -ne 4) {
        throw "External owner overrides overwritten: expected=0.93,0.94,4 actual=$actual"
    }
}

# 10. Only seed flags belonging to the external domain. Capture flags stay false;
# unrelated _applied flags stay false, preventing any Unity native getters/setters.
$shadowFlags = @('_appliedSoftParticles','_appliedPostFx','_appliedPixelLightCount',
    '_appliedReflectionProbes','_appliedSoftVegetation','_appliedShadowResolution',
    '_appliedShadowCascades','_appliedShadowDist')
$lodFlags = @('_appliedLayerCull','_appliedPropLayerCull','_appliedLodBias','_appliedShadowDist',
    '_appliedBuildingLod','_appliedTreeLod','_appliedPropLod','_appliedVehicleLod','_appliedBuildingMaxPropDist')
$acmeFlags = @('_appliedFarClip','_appliedShadowDist')
foreach ($owner in 'RenderItDetected','UlodDetected','AcmeDetected') {
    Test-Check "Golden rollback GPU [$owner]" {
        $cfg = New-Config
        $gpu = New-TestGpu
        $det = $gpuType.GetField('_compat', $flags).GetValue($gpu)
        $detType.GetField($owner).SetValue($det, $true)
        $ownedFlags = if ($owner -eq 'RenderItDetected') { $shadowFlags } elseif ($owner -eq 'AcmeDetected') { $acmeFlags } else { $lodFlags }
        foreach ($name in $ownedFlags) { $gpuType.GetField($name,$flags).SetValue($gpu,$true) }
        $gpuType.GetMethod('RestoreVanilla', [type[]]@($cfgType)).Invoke($gpu,@($cfg))
        foreach ($field in ($gpuType.GetFields($flags) | Where-Object { $_.Name -like '_applied*' })) {
            Assert-Equal ($field.GetValue($gpu)) $false "GPU rollback.$($field.Name)"
        }
        Assert-Equal ($detType.GetField($owner).GetValue($det)) $true 'GPU rollback preserves detection'
    }
}
Test-Check 'Golden rollback VisualEnhancer [RenderItDetected]' {
    $cfg = New-Config
    $gpu = New-TestGpu
    $det = $gpuType.GetField('_compat',$flags).GetValue($gpu)
    $det.RenderItDetected = $true
    $runtimeType = $rc.GetType('CS1Turbo.CS1TurboRuntime',$true)
    $gpuField = $runtimeType.GetField('GpuOpt',[Reflection.BindingFlags]'Public,NonPublic,Static')
    $previous = $gpuField.GetValue($null)
    try {
        $gpuField.SetValue($null,$gpu)
        $visualEnhancerType = $rc.GetType('CS1Turbo.Optimizations.VisualEnhancer',$true)
        $visual = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($visualEnhancerType)
        $visualFlags = @($visualEnhancerType.GetFields($flags) | Where-Object { $_.Name -like '_applied*' })
        foreach ($field in $visualFlags) { $field.SetValue($visual,$true) }
        # _captured=false makes a missing ownership guard leave flags set (no native fallback).
        $visualEnhancerType.GetMethod('RestoreVanilla',[type[]]@($cfgType)).Invoke($visual,@($cfg))
        foreach ($field in $visualFlags) { Assert-Equal ($field.GetValue($visual)) $false "Visual rollback.$($field.Name)" }
        Assert-Equal $det.RenderItDetected $true 'Visual rollback preserves detection'
    }
    finally { $gpuField.SetValue($null,$previous) }
}

# 11. v1.3 Release exclusion & Category C ownership guards
Test-Check 'v1.3 Release exclusion (RenderDiagProfiler absent)' {
    if ($null -ne $rc.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
        throw 'RenderDiagProfiler leaked into Release build!'
    }
}
Test-Check 'Category C guard: BuildingPropsCache respects PropControl' {
    $cfg = New-Config; $cfg.Enabled = $true; $cfg.EnableBuildingPropsCache = $true
    $gpu = New-TestGpu
    $det = $gpuType.GetField('_compat', $flags).GetValue($gpu)
    $det.PropControlDetected = $true
    $rtType = $rc.GetType('CS1Turbo.CS1TurboRuntime', $true)
    $gpuField = $rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,NonPublic,Static')
    $prev = $gpuField.GetValue($null)
    $bpc = $rc.GetType('CS1Turbo.Optimizations.BuildingPropsCache', $true)
    try {
        $gpuField.SetValue($null, $gpu)
        $bpc.GetMethod('UpdateConfig', [type[]]@($cfgType)).Invoke($null, @($cfg))
        Assert-Equal ([bool]$bpc.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) $false 'BPC runtimeEnabled with PropControl'
    } finally { $gpuField.SetValue($null, $prev) }
}
Test-Check 'Category C guard: SelectiveShadowCaster respects RenderIt' {
    $cfg = New-Config; $cfg.Enabled = $true; $cfg.EnableSelectiveShadowCaster = $true
    $gpu = New-TestGpu
    $det = $gpuType.GetField('_compat', $flags).GetValue($gpu)
    $det.RenderItDetected = $true
    $rtType = $rc.GetType('CS1Turbo.CS1TurboRuntime', $true)
    $gpuField = $rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,NonPublic,Static')
    $prev = $gpuField.GetValue($null)
    $ssc = $rc.GetType('CS1Turbo.Optimizations.SelectiveShadowCaster', $true)
    $patchedField = $ssc.GetField('_isPatched', [Reflection.BindingFlags]'NonPublic,Static')
    $prevPatched = $patchedField.GetValue($null)
    try {
        $gpuField.SetValue($null, $gpu)
        $patchedField.SetValue($null, $true)
        $ssc.GetMethod('UpdateConfig', [type[]]@($cfgType)).Invoke($null, @($cfg))
        Assert-Equal ([bool]$ssc.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) $false 'SSC runtimeEnabled with RenderIt'
    } finally {
        $patchedField.SetValue($null, $prevPatched)
        $gpuField.SetValue($null, $prev)
    }
}

if ($failures.Count -ne 0) {
    Write-Output "V124 checks: FAIL ($($failures.Count) independent checks failed)."
    exit 1
}
Write-Output 'V124 checks: PASS (all requested offline checks).'
