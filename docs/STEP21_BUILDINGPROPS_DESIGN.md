# CS1 Turbo v1.3 — Step 2.1 `BuildingPropsCache` & Per-Thread `-RenderDiag` Design

> **Status:** Design & Cecil IL Verification Complete (no `src/` files modified by this analysis).  
> **Source verified against:** `C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed\Assembly-CSharp.dll` (via Mono.Cecil IL disassembly).  
> **Base commit:** `6b5efe6` (`v1.3-rendering`).  
> **Why Step 2.1 targets `BuildingAI.RenderProps`:** Per [`STEP20_RENDERDIAG_ANALYSIS.md`](STEP20_RENDERDIAG_ANALYSIS.md), `BuildingAI.RenderProps` is the **#1 Main-Thread CPU hotspot** (`3.42 ms` excl across `1,326` calls/frame in `Center_Active1x`, `3.09 ms` across `1,328` calls/frame in `Center_Paused`, `126.5 ms` max spike). Note: because non-main-thread CPU (`30.20 ms/frame` paused) and GPU Active (`21.03–22.80 ms`) currently limit average FPS, this optimization primarily improves main-thread CPU headroom and stutter/frame pacing — and the per-OS-thread `-RenderDiag` upgrade below verifies which OS threads actually own that non-main CPU.

---

## 1. Verified `BuildingAI.RenderProps` Signatures, Control Flow & Overrides

### 1.1 Exact Signatures

| Method | Signature | Role |
| --- | --- | --- |
| **7-arg virtual** | `public virtual void BuildingAI::RenderProps(RenderManager.CameraInfo cameraInfo, ushort buildingID, ref Building data, int layerMask, ref RenderManager.Instance instance, bool renderFixed, bool renderNonfixed)` | Computes `isActive = (data.m_flags & Building.Flags.Active) != 0` (`131072 = 0x20000`) and calls the 8-arg protected overload. |
| **8-arg protected** | `protected void BuildingAI::RenderProps(RenderManager.CameraInfo cameraInfo, ushort buildingID, ref Building data, int layerMask, ref RenderManager.Instance instance, bool renderFixed, bool renderNonfixed, bool isActive)` | **Core implementation & recommended Harmony target.** |
| **7-arg override** | `public override void DummyBuildingAI::RenderProps(RenderManager.CameraInfo cameraInfo, ushort buildingID, ref Building data, int layerMask, ref RenderManager.Instance instance, bool renderFixed, bool renderNonfixed)` | Calls `ushort parent = Building.FindParentBuilding(buildingID)`. If `parent != 0`, reads `isActive` from `BuildingManager.instance.m_buildings.m_buffer[parent].m_flags & Building.Flags.Active`; otherwise from `data.m_flags & Building.Flags.Active`. Calls the 8-arg `BuildingAI::RenderProps`. |

> **Harmony Target Decision:** Patch the **8-arg protected overload** `BuildingAI::RenderProps(CameraInfo, ushort, ref Building, int, ref RenderManager.Instance, bool, bool, bool)`. Every caller in `Assembly-CSharp.dll` funnels through it, including `DummyBuildingAI` (with parent `isActive` already resolved).  
> **All callers in `Assembly-CSharp.dll` (verified):**
> - `BuildingAI::RenderInstance` (`IL_0017`, `(renderFixed=true, renderNonfixed=true)`)
> - `BuildingAI::RenderProps` (7-arg, `IL_001e`)
> - `DummyBuildingAI::RenderProps` (7-arg, `IL_0041` & `IL_0069`)
> - `CommonBuildingAI::RenderInstance` (`IL_01b5`: `(false, true)`, `IL_0320`: `(true, false)`, `IL_0a41`: `(true, true)`, `IL_0bee`: `(true, true)`)
> - `CableCarPylonAI::RenderInstance` (`IL_0025`)
> - `PowerPoleAI::RenderInstance` (`IL_0025`)

> **Interaction with `RenderDiagProfiler` (`#if RENDER_DIAG`):** `RenderDiagProfiler.cs` already patches the exact same 8-arg `BuildingAI::RenderProps` with a `Prefix`/`Finalizer` timing zone. In `-RenderDiag` builds, use explicit Harmony priority so `RenderDiagProfiler` wraps outside `BuildingPropsCache`'s `Prefix` (i.e., `RenderDiagProfiler` measures the actual cached execution time when `BuildingPropsCache` returns `false`, and skips cleanly when it returns `true` for fallback).

### 1.2 Exact 8-arg `BuildingAI::RenderProps` IL Control Flow

1. **Early exit:** If `this.m_info.m_props == null`, return.
2. **Coarse distance gate (`IL_0010..IL_0041`):**
   ```csharp
   if ((layerMask & this.m_info.m_treeLayers) == 0 &&
       !cameraInfo.CheckRenderDistance(instance.m_position, this.m_info.m_maxPropDistance + 72f))
       return;
   ```
   *(MUST stay live every frame — depends on `cameraInfo`, `instance.m_position`, `m_treeLayers`, and `m_maxPropDistance`.)*
3. **Building-level lookups (`IL_0046..IL_00b8`):**
   - `int length = data.Length;` (`Building::get_Length()`)
   - Lazy water map locals: `Texture waterHeightMap = null; Vector4 waterHeightMapping = Vector4.zero; Vector4 waterSurfaceMapping = Vector4.zero;`
   - `DistrictManager dm = Singleton<DistrictManager>.instance;`
   - `byte district = dm.GetDistrict(data.m_position);` *(uses building's own `m_position`)*
   - `Vector3 parkPos = data.m_position;`
   - `ushort parent = Building.FindParentBuilding(buildingID);`
   - If `parent != 0`, `parkPos = BuildingManager.instance.m_buildings.m_buffer[parent].m_position;` *(uses root parent's `m_position`!)*
   - `byte park = dm.GetPark(parkPos);`
4. **Per-prop loop (`i = 0 .. m_info.m_props.Length - 1`):**
   - `Randomizer r = new Randomizer((buildingID << 6) | prop.m_index);`
     - **Important:** `Randomizer` uses `prop.m_index`, whereas `m_extraData.GetUShort(i)`, `GetPropRenderID(buildingID, i, ref data)`, and `GetPropColor(buildingID, ref data, i)` use the **array loop index `i`**!
   - Probability & length filter:
     ```csharp
     if (r.Int32(100u) >= prop.m_probability || length < prop.m_requiredLength) continue;
     ```
   - **Prop branch (`prop.m_finalProp != null`):**
     1. `finalProp = prop.m_finalProp.GetVariation(ref r, ref dm.m_districts.m_buffer[district], park);`
        - **Subtle IL finding:** `PropInfo::GetVariation` reads `District.m_eventPolicies`, `DistrictPark.m_eventPolicies`, `DistrictPark.m_parkType`, and `DistrictPark.IsCampus`. Moreover, if a chosen variation has `m_eventPolicy` equal to `512 | 1024 | 2048 | 4096 | 8192 | 16384 | 32768`, it calls `PropInfo::GetColor(ref r, park, policy)` (which reads `DistrictPark.m_sports`, `m_parkPolicies`, `m_varsityColor`, and `District.m_eventPolicies`) and **overwrites `finalProp.m_color0..m_color3` in place** before recursing!
     2. `scale = finalProp.m_minScale + r.Int32(10000u) * (finalProp.m_maxScale - finalProp.m_minScale) * 0.0001f;`
     3. `color = finalProp.GetColor(ref r);`
     4. Layer/effect gate (live):
        ```csharp
        if ((layerMask & (1 << (finalProp.m_prefabDataLayer & 31))) == 0 && !finalProp.m_hasEffects)
            continue;
        ```
     5. `Vector4 objectIndex = instance.m_dataVector3;`
     6. **If `prop.m_fixedHeight`:**
        - If `!renderFixed`, continue.
        - **If `m_info.m_isFloating`:** *(full vanilla bypass recommended)* lazily computes `waterMatrix` via `TerrainManager.HeightMap_sampleWaterHeightAndNormal(instance.m_position, 0.15f, out h, out normal)`, transforms prop TRS matrix, checks `CheckRenderDistance(pos, finalProp.m_maxRenderDistance)`, calls `GetPropRenderID(buildingID, i, ref data)`, and calls the **10-arg Matrix4x4 `PropInstance.RenderInstance`** (skipping `m_eventBillboard`, `m_dynamicColor`, `m_requireWaterMap`, `m_requireHeightMap`).
        - **If `!m_info.m_isFloating`:** `pos = instance.m_dataMatrix1.MultiplyPoint(prop.m_position);` if `m_info.m_requireHeightMap`, `pos.y = instance.m_extraData.GetUShort(i) * 0.015625f;` (`1/64f`). Note: `objectIndex.z` is **NOT** cleared for fixed props! Falls through to step 8.
     7. **If `!prop.m_fixedHeight`:**
        - If `!renderNonfixed`, continue.
        - `pos = instance.m_dataMatrix1.MultiplyPoint(prop.m_position);`
        - If `!m_info.m_isFloating`, `pos.y = instance.m_extraData.GetUShort(i) * 0.015625f;`
        - If `!m_info.m_colorizeEverything || finalProp.m_isDecal`, `objectIndex.z = 0f;`
     8. **Distance gate & live dispatch (`IL_0388..IL_04ba`):**
        - If `!cameraInfo.CheckRenderDistance(pos, finalProp.m_maxRenderDistance)`, continue.
        - `InstanceID id = this.GetPropRenderID(buildingID, i, ref data);`
        - `Vector4 billboardRect = finalProp.m_eventBillboard ? this.GetEventBillboardRect(id, ref data) : Vector4.zero;`
        - `if (finalProp.m_dynamicColor) color = this.GetPropColor(buildingID, ref data, i);`
        - `float angle = data.m_angle + prop.m_radAngle;`
        - Overload selection (priority order, mutually exclusive):
          1. If `finalProp.m_requireWaterMap`: lazily call `TerrainManager.instance.GetWaterMapping(data.m_position, out waterHeightMap, out waterHeightMapping, out waterSurfaceMapping)` if `waterHeightMap == null`, then call **15-arg** `PropInstance.RenderInstance`. *(Does NOT pass `billboardRect`.)*
          2. Else if `finalProp.m_requireHeightMap`: call **12-arg** `PropInstance.RenderInstance`. *(Does NOT pass `billboardRect`.)*
          3. Else: call **10-arg billboard** `PropInstance.RenderInstance` with `billboardRect`.
   - **Tree branch (`prop.m_finalTree != null`, `IL_04bf..IL_05e2`):**
     1. `finalTree = prop.m_finalTree.GetVariation(ref r);`
     2. `scale = finalTree.m_minScale + r.Int32(10000u) * (finalTree.m_maxScale - finalTree.m_minScale) * 0.0001f;`
     3. `brightness = finalTree.m_minBrightness + r.Int32(10000u) * (finalTree.m_maxBrightness - finalTree.m_minBrightness) * 0.0001f;`
     4. Layer gate (live, no `m_hasEffects`): `if ((layerMask & (1 << (finalTree.m_prefabDataLayer & 31))) == 0) continue;`
     5. Fixed/non-fixed gate: `if (!(prop.m_fixedHeight ? renderFixed : renderNonfixed)) continue;`
     6. `pos = instance.m_dataMatrix1.MultiplyPoint(prop.m_position);`
     7. If `!prop.m_fixedHeight || m_info.m_requireHeightMap`, `pos.y = instance.m_extraData.GetUShort(i) * 0.015625f;`
     8. `Vector4 objectIndex = instance.m_dataVector3;` if `!m_info.m_colorizeEverything`, `objectIndex.z = 0f;` *(Applies to BOTH fixed and non-fixed trees!)*
     9. Call **7-arg** `TreeInstance.RenderInstance(cameraInfo, finalTree, pos, scale, brightness, objectIndex, false);` *(No `CheckRenderDistance` per tree here; `TreeInstance.RenderInstance` handles its own distance check.)*

### 1.3 ALL Subclass Overrides in `Assembly-CSharp.dll`

| Virtual Method on `BuildingAI` | Exact Signature | All Overrides in `Assembly-CSharp.dll` | Impact on Cache |
| --- | --- | --- | --- |
| `RenderProps` (7-arg) | `public virtual void RenderProps(CameraInfo, ushort, ref Building, int, ref Instance, bool, bool)` | `DummyBuildingAI` | Patching 8-arg `BuildingAI::RenderProps` catches `DummyBuildingAI` automatically. |
| `GetPropRenderID` | `protected virtual InstanceID GetPropRenderID(ushort buildingID, int propIndex, ref Building data)` | **None** in vanilla `Assembly-CSharp.dll` | Vanilla body only reads `m_info.m_randomEffectTiming` (`SetBuildingProp(buildingID, propIndex)` vs `set_Building(buildingID)`). Still detect mod overrides: if `ai.GetType()` has an overridden `GetPropRenderID` (`DeclaringType != typeof(BuildingAI)`), bypass cache to vanilla (or invoke virtually). Cache the per-type flag on slow path only (never via reflection on hot hits). |
| `GetPropColor` | `protected virtual Color GetPropColor(ushort buildingID, ref Building data, int propIndexe)` *(note vanilla param spelling)* | `RaceStartGantryAI` (reads parent `m_eventIndex` -> `RaceEventData.m_state`, `m_framesSpentInState`, `LIGHTS_COUNTDOWN_PERIOD`) | **MUST stay live** when `finalProp.m_dynamicColor` is `true` — call `ai.GetPropColor(...)` (or bypass buildings whose AI overrides `GetPropColor`, since there's only 1 subclass). Calling live preserves compatibility with mods too. |
| `GetEventBillboardRect` | `protected virtual Vector4 GetEventBillboardRect(InstanceID id, ref Building data)` | `PitStopAI`, `RaceObserverPostAI`, `RaceStartGantryAI` | **MUST stay live** when `finalProp.m_eventBillboard` is `true`. Note: vanilla `BuildingAI::GetEventBillboardRect` reads `EventManager.instance.m_raceTeamManager.m_sponsorInfos`, which can also change at runtime. |
| `RefreshInstance` (5-arg) | `public virtual void RefreshInstance(CameraInfo, ushort, ref Building, int, ref Instance)` | `CommonBuildingAI`, `DummyBuildingAI` | Both call 7-arg static `BuildingAI::RefreshInstance` (directly or via `BuildingAI::RefreshInstance`). Hook the **7-arg static** method as the single choke point! |

---

## 2. Verified `PropInstance.RenderInstance` & `TreeInstance.RenderInstance` Overloads

### 2.1 `PropInstance.RenderInstance` (called by `BuildingAI.RenderProps`)

1. **10-arg Matrix4x4 (floating fixed props only, `IL_02be`):**
   ```csharp
   public static void PropInstance.RenderInstance(
       RenderManager.CameraInfo cameraInfo,
       PropInfo info,
       InstanceID id,
       Matrix4x4 matrix,
       Vector3 position,
       float scale,
       float angle,
       Color color,
       Vector4 objectIndex,
       bool active)
   ```
   *(Bypassed entirely to vanilla when `m_info.m_isFloating == true`.)*

2. **15-arg water + height map (`IL_0444`, when `finalProp.m_requireWaterMap`):**
   ```csharp
   public static void PropInstance.RenderInstance(
       RenderManager.CameraInfo cameraInfo,
       PropInfo info,
       InstanceID id,
       Vector3 position,
       float scale,
       float angle,
       Color color,
       Vector4 objectIndex,
       bool active,
       Texture heightMap,
       Vector4 heightMapping,
       Vector4 surfaceMapping,
       Texture waterHeightMap,
       Vector4 waterHeightMapping,
       Vector4 waterSurfaceMapping)
   ```

3. **12-arg height map (`IL_048c`, when `!m_requireWaterMap && finalProp.m_requireHeightMap`):**
   ```csharp
   public static void PropInstance.RenderInstance(
       RenderManager.CameraInfo cameraInfo,
       PropInfo info,
       InstanceID id,
       Vector3 position,
       float scale,
       float angle,
       Color color,
       Vector4 objectIndex,
       bool active,
       Texture heightMap,
       Vector4 heightMapping,
       Vector4 surfaceMapping)
   ```

4. **10-arg Vector4 billboard (`IL_04b5`, default non-water/non-height props):**
   ```csharp
   public static void PropInstance.RenderInstance(
       RenderManager.CameraInfo cameraInfo,
       PropInfo info,
       InstanceID id,
       Vector3 position,
       float scale,
       float angle,
       Color color,
       Vector4 objectIndex,
       bool active,
       Vector4 billboardRect)
   ```

*(Other overloads in `PropInstance` verified NOT called by `BuildingAI.RenderProps`: 3-arg instance, 9-arg static, 11-arg Quaternion static.)*

### 2.2 `TreeInstance.RenderInstance` (called by `BuildingAI.RenderProps`)

- **7-arg static (`IL_05dd`):**
  ```csharp
  public static void TreeInstance.RenderInstance(
      RenderManager.CameraInfo cameraInfo,
      TreeInfo info,
      Vector3 position,
      float scale,
      float brightness,
      Vector4 objectIndex,
      bool disableRuined) // always passed false
  ```

*(Note: `TreeInstance.RenderInstance(CameraInfo, uint, int)` is NOT called here.)*

---

## 3. Exact Static vs Dynamic Split

### 3.1 Static (Cached Per Building Slot — Zero Recomputation on Hit)

Computed once when filling/rebuilding a building's cache slot, stored in flat pre-allocated `struct` pool entries:

- `District` / `Park` lookup (including `FindParentBuilding` traversal for `parkPos`)
- `Randomizer((buildingID << 6) | prop.m_index)` evaluation
- `r.Int32(100u) < prop.m_probability && length >= prop.m_requiredLength` compaction (skipped props take zero pool entries!)
- `PropInfo.GetVariation(ref r, ref district, park)` and `TreeInfo.GetVariation(ref r)`
- `scale` (`m_minScale..m_maxScale`) and tree `brightness` (`m_minBrightness..m_maxBrightness`)
- Static `color = finalProp.GetColor(ref r)` (used when `!finalProp.m_dynamicColor`)
- `worldPos = instance.m_dataMatrix1.MultiplyPoint(prop.m_position)` with `worldPos.y` overwritten from `instance.m_extraData.GetUShort(propArrayIndex) * 0.015625f` when:
  - Prop: `!prop.m_fixedHeight || m_info.m_requireHeightMap` (valid only when `!m_info.m_isFloating`)
  - Tree: `!prop.m_fixedHeight || m_info.m_requireHeightMap`
  *(Note: `m_extraData` is updated inside `BuildingAI.RefreshInstance`, which invalidates the slot immediately. Even so, storing `ushort CachedExtraY` or `bool UsesExtraY` lets us verify/read `instance.m_extraData.GetUShort(e.PropArrayIndex) * 0.015625f` live only if desired — reading it on a cache miss + invalidating on `RefreshInstance` keeps `worldPos` completely ready on hit; reading `m_extraData` live costs ~1 ushort load if you want belt-and-suspenders safety against direct mod writes to `m_extraData`.)*
- `angle = data.m_angle + prop.m_radAngle`
- `propArrayIndex` (`i` in `m_info.m_props[]`, needed for `GetPropRenderID` / `GetPropColor` / optional `m_extraData` verification)
- Precomputed `InstanceID` (valid only when `ai` does **not** override `GetPropRenderID` — computed using `m_info.m_randomEffectTiming ? SetBuildingProp(id, i) : set_Building(id)` **or** read `m_info.m_randomEffectTiming` live in 1 branch!)
- **Fixed / non-fixed partition:** Store fixed entries contiguously in `[Start .. Start + FixedCount)` and non-fixed entries in `[Start + FixedCount .. Start + TotalCount)`. When `CommonBuildingAI.RenderInstance` passes `(renderFixed=true, renderNonfixed=false)` or `(false, true)`, the hit loop iterates **only** the requested slice with zero per-prop branching!
- Precomputed `int CombinedLayerMask` across fixed entries and across non-fixed entries (plus `bool AnyHasEffects`) for fast whole-slice skipping when neither layer nor effect matches!

### 3.2 MUST-STAY-LIVE Per Frame (Read Directly on Every Cache Hit)

| Field / Call | Why It Must Stay Live |
| --- | --- |
| `isActive` parameter (8-arg `RenderProps`) | Lights/animations toggle on building power, abandonment, parent active state (`DummyBuildingAI`). |
| `instance.m_dataVector3` | Per-building shader `objectIndex` (color variation / selection highlight / info-mode tinting). Apply `z = 0f` rule live for non-fixed props if `!m_info.m_colorizeEverything \|\| finalProp.m_isDecal`, and for all trees if `!m_info.m_colorizeEverything`. |
| `instance.m_dataTexture0`, `m_dataVector1`, `m_dataVector2` | Height map & mapping vectors passed to 12-arg / 15-arg `PropInstance.RenderInstance`. |
| `m_info.m_treeLayers`, `m_info.m_maxPropDistance`, `instance.m_position` | Coarse building-level `CheckRenderDistance` gate (`+72f`). |
| `finalProp.m_maxRenderDistance` | Per-prop `cameraInfo.CheckRenderDistance(worldPos, finalProp.m_maxRenderDistance)` (camera moves, mods adjust LOD distances). |
| `finalProp.m_prefabDataLayer` / `finalTree.m_prefabDataLayer` | `layerMask` varies per render pass / camera. |
| `finalProp.m_hasEffects` | Props with effects bypass the `layerMask` cull check. |
| `finalProp.m_eventBillboard` -> `ai.GetEventBillboardRect(id, ref data)` | Dynamic sponsor/race/team billboards (`PitStopAI`, `RaceObserverPostAI`, `RaceStartGantryAI`, `EventManager.m_sponsorInfos`). |
| `finalProp.m_dynamicColor` -> `ai.GetPropColor(buildingID, ref data, propIndex)` | Dynamic countdown/event colors (`RaceStartGantryAI`). |
| `finalProp.m_requireWaterMap` -> `TerrainManager.GetWaterMapping(...)` | Lazy per-call water map lookup using `data.m_position` (must not hold stale `Texture` across map/water changes). |
| `finalProp.m_requireHeightMap` | Chooses 12-arg heightMap vs 10-arg billboard overload. |
| `m_info.m_randomEffectTiming` | Determines `InstanceID.SetBuildingProp` vs `set_Building` (cheap 1-bool check if not already baked into fingerprint). |
| `m_info.m_isFloating` | **Full vanilla bypass** — floating buildings recompute water height/normal matrix every frame and use 10-arg `Matrix4x4` overload. |
| Overridden `GetPropRenderID` | **Full vanilla bypass** if `ai.GetType()` overrides `BuildingAI.GetPropRenderID` (none in vanilla; protects modded AIs). |

*(Note: `BuildingPropsCache` stores references to `PropInfo` / `TreeInfo` inside the pool entries. All entries MUST be cleared with `Array.Clear` on `OnLevelUnloading`, `OnLevelLoaded`, `RemoveHarmony`, and disable so Unity can GC unloaded prefabs cleanly.)*

---

## 4. Data Structures (C# 3.0 / .NET 3.5, Bounded Memory, Zero Hot Allocations)

```csharp
// Fixed, bounded limits — NO unbounded List/Dictionary growth.
private const int MaxCachedBuildings = 4096;
private const int MaxPooledEntries   = 65536; // Avg ~16 compacted props/building across 4,096 buildings

private struct CachedPropEntry
{
    public PropInfo FinalProp;    // null if Tree entry
    public TreeInfo FinalTree;    // null if Prop entry
    public Vector3  WorldPos;
    public float    Scale;
    public float    AngleOrBrightness; // Prop: data.m_angle + prop.m_radAngle | Tree: brightness
    public Color    StaticColor;       // Prop only (overridden live if m_dynamicColor)
    public short    PropArrayIndex;    // Loop index i into m_info.m_props[] (NOT prop.m_index!)
    public byte     Flags;             // bit0=IsTree, bit1=IsFixedHeight
}

private struct CachedBuildingSlot
{
    // Mapping & validity
    public int      BuildingId;        // -1 = empty slot
    public int      DistrictEpoch;     // Must match global _districtEpoch
    public uint     LastUseStamp;      // O(1) clock/age eviction (or ring eviction)

    // O(1) CSM / mod-safe fingerprint
    public BuildingInfo       Info;
    public BuildingInfo.Prop[] PropsArray;
    public Vector3  DataPos;
    public float    DataAngle;
    public int      DataLength;
    public ushort   DirectParentId;
    public ushort   RootParentId;
    public Vector3  RootParentPos;     // Valid when RootParentId != 0
    public Vector3  InstancePos;
    public float    MatM00, MatM02;    // Rotation check on instance.m_dataMatrix1
    public float    MatM03, MatM13, MatM23; // Translation check on instance.m_dataMatrix1
    public bool     RequireHeightMap;
    public bool     ColorizeEverything;
    public bool     RandomEffectTiming;

    // Partitioned pool slice
    public int      PoolStart;
    public int      FixedCount;        // [PoolStart .. PoolStart + FixedCount)
    public int      TotalCount;        // [PoolStart + FixedCount .. PoolStart + TotalCount)
    public int      FixedLayerMask;
    public int      NonFixedLayerMask;
    public bool     FixedHasEffects;
    public bool     NonFixedHasEffects;
}
```

- **Dynamic `BuildingManager.m_buildings.m_size` (Limit Changer / 81 Tiles safe):**
  - Do NOT hardcode `49152` as the lookup array length!
  - Either maintain a resize-on-level-load `int[] _buildingToSlot` sized to `Math.Max(49152, bm.m_buildings.m_size)` (strictly bounds-checked: `if ((uint)buildingID >= (uint)_buildingToSlot.Length) return true;` -> vanilla fallback), OR use a fixed-size open-addressed / direct-mapped hash table (`MaxCachedBuildings` slots, zero resizing ever!).
  - **Recommended:** Direct-mapped / small fixed-size `ushort[] _buildingToSlot` lazily ensured only on level load / invalidate (outside hot path) with bounds check fallback to vanilla if `buildingID >= _buildingToSlot.Length`, **plus** a fixed `MaxCachedBuildings = 4096` slot array and `MaxPooledEntries = 65536` flat entry pool.
  - **O(1) bounded eviction (no leaks, no per-frame compaction):** Maintain a simple `_poolCursor` and `_slotCursor` (ring buffer / clear-when-full). When `_slotCursor >= MaxCachedBuildings` or `_poolCursor + needed > MaxPooledEntries`, either recycle oldest ring slot OR reset pool cursor (with a `ClearSlot` clearing the displaced building's `_buildingToSlot[oldId] = -1`). Clearing the pool on overflow is O(1) amortized, zero-alloc, completely leak-free, and never leaves dangling `_buildingToSlot` indices! (Also handle `needed > MaxPooledEntries` or `props.Length > 256` -> bypass single building to vanilla.)

---

## 5. Exact Invalidation Hooks & Proof of Correctness

### 5.1 Complete Harmony Invalidation Hook Table (All Verified Signatures)

| Target Method | Hook | Action | What It Covers |
| --- | --- | --- | --- |
| `BuildingAI::RefreshInstance(BuildingInfo, RenderManager.CameraInfo, ushort, ref Building, int, ref RenderManager.Instance, bool)` *(static 7-arg)* | Postfix | `InvalidateBuilding(buildingID)` | Single choke point called by `BuildingAI`, `CommonBuildingAI`, and `DummyBuildingAI` `RefreshInstance` — covers `m_extraData` height updates, terrain changes, collapsed/upgraded states, and `m_dataMatrix1` refreshes. |
| `BuildingManager::ReleaseBuildingImplementation(ushort, ref Building)` | Postfix | `InvalidateBuilding(building)` | Building demolished/released (called by `ReleaseBuilding`). |
| `BuildingManager::RelocateBuildingImpl(ushort, ref Building, Vector3, float, bool)` | Postfix | `InvalidateBuilding(building)` (and bump `_parentEpoch` if `data.m_subBuilding != 0`? Actually fingerprint covers `RootParentPos`!) | Building or sub-building moved/rotated (called by `RelocateBuilding` & `RelocateSubBuilding`). |
| `BuildingManager::UpdateBuildingInfo(ushort, ref Building, BuildingInfo)` | Postfix | `InvalidateBuilding(building)` | Building upgraded/info swapped (called by `UpgradeBuilding(ushort, bool)` and mods). |
| `BuildingManager::UpdateBuildingRenderer(ushort, ref Building, bool, bool)` | Postfix | `InvalidateBuilding(building)` | Any renderer refresh triggered by vanilla or mods (called by 2-arg and 3-arg overloads). |
| `Building::TerrainUpdated(ushort, float, float, float, float)` | Postfix | `InvalidateBuilding(buildingID)` | Terrain sculpting/height changes affecting a building (called by `BuildingManager::TerrainUpdated`). |
| `DistrictManager::AreaModified(int, int, int, int, bool)` | Postfix | `BumpDistrictEpoch()` | District paint/erase, `SetDistrictPolicy`, `UnsetDistrictPolicy`, `SetCityPolicy`, `UnsetCityPolicy`. |
| `DistrictManager::ParksAreaModified(int, int, int, int, bool)` | Postfix | `BumpDistrictEpoch()` | Park/Campus/Industry/Airport/Pedestrian paint/erase, `SetParkPolicy`, `UnsetParkPolicy`, `SetCityPolicy`, `UnsetCityPolicy`. |
| `DistrictManager::RefreshHiddenCampusPolicies()` | Postfix | `BumpDistrictEpoch()` | Central choke point for `SetParkTypeLevel` (`CreatePark`, `ReleaseParkImplementation`, `CheckParkGates`, `LateUpdateData`, `RefreshCampusLevel`, `LevelUp`), `DistrictPark::SetPolicy`/`UnsetPolicy`, `DistrictPark::SetVarsityIdentity`. |
| `DistrictManager::ReleaseDistrictImplementation(byte, ref District)` | Postfix | `BumpDistrictEpoch()` | District deletion (does not call `AreaModified`). |
| `DistrictManager::ReleaseParkImplementation(byte, ref DistrictPark)` | Postfix | `BumpDistrictEpoch()` | Park deletion (also calls `SetParkTypeLevel` -> `RefreshHiddenCampusPolicies`, safe double-coverage). |
| `DistrictPark::ResetVarsity(byte)` | Postfix | `BumpDistrictEpoch()` | Varsity identity/color reset (`ResetCampus`). |

*(Note: `District::m_Style` affects building spawning only, not `PropInfo::GetVariation` or `BuildingAI::RenderProps`. No style hook is required. `BuildingManager::CreateBuilding` leaves new slots uncached until first render, and if a building ID is reused after release, `ReleaseBuildingImplementation` + fingerprint check invalidate it.)*

### 5.2 Defense-in-Depth Invalidation Proof

1. **Structural / placement / terrain changes:** Covered by `RefreshInstance(7-arg)`, `ReleaseBuildingImplementation`, `RelocateBuildingImpl`, `UpdateBuildingInfo`, `UpdateBuildingRenderer(4-arg)`, `Building::TerrainUpdated(5-arg)`.
2. **District / park / policy / varsity changes:** Every writer of `District::m_eventPolicies`, `DistrictPark::m_eventPolicies`, `DistrictPark::m_parkType`, and `DistrictPark::m_varsityColor` verified via Cecil `stfld` scan funnels through `AreaModified`, `ParksAreaModified`, `RefreshHiddenCampusPolicies`, `ReleaseDistrictImplementation`, `ReleaseParkImplementation`, or `ResetVarsity` — all bump `_districtEpoch` via `Interlocked.Increment` (O(1), zero-alloc).
3. **CSM Multiplayer & direct-struct-mutation mods (Move It, Prop Anarchy, RICO):** Even if a mod or CSM sync packet directly mutates `BuildingManager.m_buildings.m_buffer[id]` or `RenderManager.Instance` without calling the hooked methods, the **inline O(1) fingerprint check** catches any change to `m_info`, `m_info.m_props`, `data.m_position`, `data.m_angle`, `data.Length`, `data.m_parentBuilding`, `rootParent.m_position`, `instance.m_position`, `instance.m_dataMatrix1` (translation + rotation), `m_requireHeightMap`, `m_colorizeEverything`, or `m_randomEffectTiming`.
4. **Session lifecycle & memory safety:** Full `ResetSessionCache()` (`Array.Clear` of all slots, pool entries, and `_buildingToSlot`) runs on `OnLevelLoaded`, `OnLevelUnloading`, `RemoveHarmony`, config toggle OFF, Safe Mode, Unclean Shutdown Guard, and Full Rollback to Vanilla.
5. **Exception safety:** Outer `try/catch` routes errors through `SafetyGuard` error counting/trip (`MaxConsecutiveErrors = 3`). Once tripped, `BuildingPropsCache` immediately returns `true` (pure vanilla fallback) with zero further overhead.

### 5.3 Known Subtlety & Safety Notes

- **Parent-chain cycles:** `Building.FindParentBuilding` caps traversal at `49152` iterations; mirror a bounded loop (or call `Building.FindParentBuilding` only on cache miss, never on cache hit!).
- **Sub-building `DummyBuildingAI`:** Always receives the parent's `isActive` flag in the 8-arg `RenderProps` call, and `isActive` is never cached — so power/active toggling on parent buildings works accurately with zero extra logic.
- **Unloading/Reloading prefabs:** Because `CachedPropEntry` holds `PropInfo`/`TreeInfo` references, `OnLevelUnloading` MUST clear the entire pool to avoid leaking Unity prefab assets across city reloads.

---

## 6. Per-OS-Thread CPU Profiling Design for `-RenderDiag` (`#if RENDER_DIAG` ONLY)

### 6.1 Problem in Step 2.0

In `src/Diagnostics/RenderDiagProfiler.cs` (lines 809–817), Step 2.0 measured:
- `GetThreadTimes(GetCurrentThread(), ...)` -> `main_thread_cpu_total_ms_frame`
- `GetProcessTimes(GetCurrentProcess(), ...)` -> `process_all_threads_cpu_ms_frame`

Subtracting `ProcAllThreadsCpu - MainCpuExec` (`43.01 - 12.81 = 30.20 ms/frame` paused) aggregates **every** non-main OS thread in `Cities.exe`: Unity's `GfxDeviceWorker` (RenderThread), `SimulationManager` thread, `PathManager` thread, FMOD audio, AMD/DX11 driver worker threads, Mono GC/worker threads, and overlays. Attributing that aggregate solely to Unity's RenderThread risks misdiagnosis.

### 6.2 Zero-Hot-Path-Allocation Two-Snapshot Design

Strictly inside `#if RENDER_DIAG` (excluded completely from standard release DLL). **Zero calls per frame** — runs ONLY once inside `StartCapture(label)` and once inside `StopAndExport(label)`.

1. **Win32 snapshot API (`kernel32.dll`, documented APIs only — reliable on old Unity 5.6 Mono 2.0/3.5):**
   - `CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD = 0x00000004, 0)`
   - `Thread32First` / `Thread32Next` using `[StructLayout(LayoutKind.Sequential)] struct THREADENTRY32` (`dwSize = 28`) filtered to `th32OwnerProcessID == GetCurrentProcessId()`.
   - For each matching `tid`:
     - `OpenThread(THREAD_QUERY_LIMITED_INFORMATION = 0x0800, false, tid)` (fallback to `THREAD_QUERY_INFORMATION = 0x0040` if denied).
     - `GetThreadTimes(hThread, out creation, out exit, out kernel100ns, out user100ns)`.
     - Best-effort `QueryThreadCycleTime(hThread, out cycles)` (already declared in `RenderDiagProfiler.cs`).
     - Always `CloseHandle(hThread)` in a `finally` block (and `CloseHandle(snapshot)` at the end).
   - Capture main thread's exact OS TID via `GetCurrentThreadId()` (NOT `Thread.CurrentThread.ManagedThreadId`!).
2. **Optional enrichment at export time (`StopAndExport` only):**
   - Match each `tid` against `Process.GetCurrentProcess().Threads` (best-effort `try/catch` — Mono can occasionally throw or omit fields) to record:
     - `ThreadState` (e.g., `Running`, `Wait`)
     - `WaitReason` (only when `ThreadState == ThreadState.Wait`)
     - `StartAddress` mapped to module name via `Process.Modules` (e.g., `Cities.exe`, `UnityPlayer`, `atidxx64.dll`, `fmod*`, etc.)
   - Optional dynamic lookup of `GetThreadDescription` via `GetProcAddress(GetModuleHandle("kernel32.dll"), "GetThreadDescription")` (Win10 1607+; Unity 5.6 rarely sets thread names, so empty string `""` is expected and handled gracefully).
3. **Delta & Accounting (Export JSON `"os_threads"`):**
   - Match `tid` present in both start and end snapshots (and verify `creationTime` matches to detect OS TID reuse!).
   - Compute per thread: `kernel_ms_frame`, `user_ms_frame`, `total_ms_frame`, `util_pct_of_wall`, `cycles_frame`, `is_main`, `state`, `wait_reason`, `start_module`, `name`.
   - Sort descending by `total_ms_frame` and emit **top 16 OS threads**.
   - Also emit reconciliation fields:
     - `main_thread_os_tid`
     - `snapshot_thread_count_start` / `snapshot_thread_count_end`
     - `matched_thread_count` / `exited_or_new_count`
     - `sum_matched_threads_cpu_ms_frame`
     - `unaccounted_short_lived_cpu_ms_frame` = `process_all_threads_cpu_ms_frame - sum_matched_threads_cpu_ms_frame` (clearly separates short-lived worker threads from persistent threads).
4. **How to interpret in A/B captures:**
   - Compare `Center_Active1x` vs `Center_Paused`: the thread whose `total_ms_frame` drops sharply on pause is `SimulationManager` / `PathManager`.
   - Compare `BuildingPropsCache OFF` vs `ON` with sim paused: main thread (`is_main=true`) drops directly; any separate saturated ~20–30 ms thread whose `start_module` is `Cities.exe` (or `UnityPlayer`) and stays high while paused is Unity's RenderThread (`GfxDeviceWorker`) vs driver threads (`atidxx64.dll`/`amdxc64.dll`).
