# Offline verification for CS1 Turbo v1.3 Phase 1 (no game launch, no live deploy).
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$expectedBase = '57ebacbda2a53044cdf82a4a86feb1a99ba7f390'
$expectedLiveDllSha = '693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE'

# 1. Git invariants
$branch = (git -C $root rev-parse --abbrev-ref HEAD).Trim()
if ($branch -ne 'v1.3-rendering') { throw "Expected branch v1.3-rendering, got $branch" }
$mainCommit = (git -C $root rev-parse main).Trim()
$tagCommit = (git -C $root rev-parse 'v1.2.3^{commit}').Trim()
if ($mainCommit -ne $expectedBase -or $tagCommit -ne $expectedBase) {
    throw "Base invariant failed: main=$mainCommit v1.2.3=$tagCommit expected=$expectedBase"
}
git -C $root merge-base --is-ancestor v1.2.3 HEAD
if ($LASTEXITCODE -ne 0) { throw 'Tag v1.2.3 is not an ancestor of HEAD' }
Write-Output "Git invariants: PASS (branch=$branch, main=v1.2.3=$expectedBase)"

# 2. Research documentation presence & required sections
$docPath = Join-Path $root 'docs\PHASE1_RENDERING_RESEARCH.md'
if (-not (Test-Path -LiteralPath $docPath)) { throw "Missing research doc: $docPath" }
$docText = [IO.File]::ReadAllText($docPath, [Text.Encoding]::UTF8)
foreach ($marker in @(
    '## 1. Exekutivn',
    '## 2. Audit Unity 5.6.7f1',
    '## 3. Audit vanilla CS1 shader',
    '## 4. Renderovac',
    '## 5. Open-Source',
    '## 6. Matice proveditelnosti',
    '## 7. Konkr',
    'INSTANCING_ON',
    'MULTI_INSTANCE',
    'm_batchedCalls',
    'DrawMeshInstancedIndirect',
    'LightAndShadeCS1'
)) {
    if ($docText.IndexOf($marker, [StringComparison]::Ordinal) -lt 0) {
        throw "Research doc missing expected marker: $marker"
    }
}
Write-Output 'Research doc checks: PASS (all required sections and markers present)'

# 3. UnityEngine 5.6.7f1 instancing API checks
$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
$cs1Data = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data'
foreach ($name in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}

$gfx = [UnityEngine.Graphics]
$hasDmi = @($gfx.GetMethods([Reflection.BindingFlags]'Public,Static') | Where-Object { $_.Name -eq 'DrawMeshInstanced' }).Count -gt 0
$hasDmii = @($gfx.GetMethods([Reflection.BindingFlags]'Public,Static') | Where-Object { $_.Name -eq 'DrawMeshInstancedIndirect' }).Count -gt 0
$hasSupp = $null -ne [UnityEngine.SystemInfo].GetProperty('supportsInstancing')
$hasMatInst = $null -ne [UnityEngine.Material].GetProperty('enableInstancing')
$mpb = [UnityEngine.MaterialPropertyBlock]
$hasVecArr = @($mpb.GetMethods([Reflection.BindingFlags]'Public,Instance') | Where-Object { $_.Name -eq 'SetVectorArray' }).Count -gt 0
$hasMatArr = @($mpb.GetMethods([Reflection.BindingFlags]'Public,Instance') | Where-Object { $_.Name -eq 'SetMatrixArray' }).Count -gt 0
if (-not ($hasDmi -and $hasDmii -and $hasSupp -and $hasMatInst -and $hasVecArr -and $hasMatArr)) {
    throw "Unity instancing API check failed: DMI=$hasDmi DMII=$hasDmii Supp=$hasSupp Mat=$hasMatInst VecArr=$hasVecArr MatArr=$hasMatArr"
}
Write-Output 'Unity 5.6.7f1 instancing API checks: PASS'

# 4. Shader keyword binary scan with positive control (pure PowerShell, Latin-1 byte-preserving)
$latin1 = [Text.Encoding]::GetEncoding(28591)
function Count-Ascii([string]$filePath, [string]$needle) {
    $text = $latin1.GetString([IO.File]::ReadAllBytes($filePath))
    $count = 0
    $idx = 0
    while (($idx = $text.IndexOf($needle, $idx, [StringComparison]::Ordinal)) -ge 0) {
        $count++
        $idx += $needle.Length
    }
    return $count
}

$defaultRes = Join-Path $cs1Data 'Resources\unity default resources'
$resAssets = Join-Path $cs1Data 'resources.assets'
$ctrlCount = Count-Ascii $defaultRes 'INSTANCING_ON'
$cs1InstCount = Count-Ascii $resAssets 'INSTANCING_ON'
$cs1MultiCount = Count-Ascii $resAssets 'MULTI_INSTANCE'
$cs1SingleCount = Count-Ascii $resAssets 'SINGLE_INSTANCE'
if ($ctrlCount -le 0) { throw "Positive control failed: unity default resources INSTANCING_ON=$ctrlCount" }
if ($cs1InstCount -ne 0) { throw "Unexpected INSTANCING_ON hits in resources.assets: $cs1InstCount" }
if ($cs1MultiCount -le 0 -or $cs1SingleCount -le 0) {
    throw "Expected MULTI_INSTANCE/SINGLE_INSTANCE in resources.assets: multi=$cs1MultiCount single=$cs1SingleCount"
}
Write-Output "Shader keyword scan: PASS (control INSTANCING_ON=$ctrlCount, resources INSTANCING_ON=$cs1InstCount, MULTI_INSTANCE=$cs1MultiCount, SINGLE_INSTANCE=$cs1SingleCount)"

# 5. Assembly-CSharp batching invariants
$asm = [Reflection.Assembly]::LoadFrom("$managed\Assembly-CSharp.dll")
$allFlags = [Reflection.BindingFlags]'Public,NonPublic,Instance,Static'
$checks = @(
    @{ Type = 'PropInfo'; Field = 'm_lodMeshCombined16'; Expect = $true },
    @{ Type = 'TreeInfo'; Field = 'm_lodMesh16'; Expect = $true },
    @{ Type = 'VehicleInfoBase'; Field = 'm_lodMeshCombined16'; Expect = $true },
    @{ Type = 'CitizenInfo'; Field = 'm_lodMeshCombined16'; Expect = $true },
    @{ Type = 'BuildingInfoBase'; Field = 'm_lodMeshCombined8'; Expect = $true },
    @{ Type = 'BuildingInfoBase'; Field = 'm_lodMeshCombined16'; Expect = $false }
)
foreach ($c in $checks) {
    $t = $asm.GetType($c.Type, $true)
    $exists = $null -ne $t.GetField($c.Field, $allFlags)
    if ($exists -ne $c.Expect) {
        throw "Batching invariant failed: $($c.Type).$($c.Field) exists=$exists expected=$($c.Expect)"
    }
}
$rg = $asm.GetType('RenderGroup', $true)
if ($null -eq $rg.GetMethod('RenderMesh', $allFlags)) { throw 'Missing RenderGroup.RenderMesh' }
Write-Output 'Assembly-CSharp batching invariants: PASS'

# 6. Live deployed DLL safety check (must remain untouched v1.2.3)
$liveDll = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines\Addons\Mods\CS1Turbo\CS1Turbo.dll'
if (Test-Path -LiteralPath $liveDll) {
    $liveHash = (Get-FileHash -LiteralPath $liveDll -Algorithm SHA256).Hash
    if ($liveHash -ne $expectedLiveDllSha) {
        throw "Live deployed DLL SHA256 changed! Got $liveHash expected $expectedLiveDllSha"
    }
    Write-Output "Live DLL untouched check: PASS ($liveHash)"
} else {
    Write-Output 'Live DLL untouched check: SKIP (not present on disk)'
}
