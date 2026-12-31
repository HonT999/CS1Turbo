// Clean-room Unity 5.6.7f1 DX11 building LOD shader (DrawMeshInstancedIndirect).
// BuildingLodInstance is EXACTLY 96 bytes, six float4 values without padding:
// m0 = byte 0, m1 = 16, m2 = 32, state = 48, objectIndex = 64, color = 80.
// state = (fireDamage, reserved, abandoned, foundationStretch).
// XYS = normal XY / INVERTED specular. ACI = INVERTED alpha / INVERTED colorMask / STRAIGHT illum.
// Engine textures are uniforms, not material defaults, so Shader.SetGlobalTexture remains effective.
// Set _HasBuildingBase / _HasBuildingGlobals only after the respective engine textures are bound.
Shader "CS1Turbo/BuildingLodInstancedIndirect"
{
    Properties
    {
        _MainTex ("Atlas Diffuse (RGB)", 2D) = "white" {}
        _XYSMap ("Atlas XYS (NormalXY / InvSpecular)", 2D) = "white" {}
        _HasXysMap ("Has XYS Map", Float) = 0
        _ACIMap ("Atlas ACI (InvAlpha / InvColorMask / Illum)", 2D) = "black" {}
        _HasAciMap ("Has ACI Map", Float) = 0
        _HasObjectColorMap ("Has Object Color Map", Float) = 0
        _HasBuildingBase ("Has Building Base Textures", Float) = 0
        _HasBuildingGlobals ("Has Building Damage and Light Textures", Float) = 0
        _FloorParams ("First Floor Start / Top / Upper Floor Height", Vector) = (0, 3, 3, 0)
    }
    SubShader
    {
        Tags { "Queue"="Geometry" "RenderType"="Opaque" }
        LOD 200
        Cull Back
        ZWrite On

        CGINCLUDE
        #include "UnityCG.cginc"
        #include "Lighting.cginc"
        #include "AutoLight.cginc"

        struct BuildingLodInstance
        {
            float4 m0;
            float4 m1;
            float4 m2;
            float4 state;
            float4 objectIndex;
            float4 color;
        };

        StructuredBuffer<BuildingLodInstance> _CS1BuildingLodInstances;
        sampler2D _MainTex, _XYSMap, _ACIMap, _ObjectColorMap;
        sampler2D _BuildingBaseDiffuse, _BuildingBaseNormal;
        sampler2D _BuildingBurnedDiffuse, _BuildingAbandonedDiffuse, _BuildingLightColorPalette;
        sampler2D _LightBuffer;
        float _HasXysMap, _HasAciMap, _HasObjectColorMap;
        float _HasBuildingBase, _HasBuildingGlobals;
        float4 _FloorParams;
        float _CS1BldNightFactor; // Engine/lab global, 0 = day, 1 = night.
        float _CS1BldBaseInstance; // Shared StructuredBuffer start index (DX11 SV_InstanceID starts at 0).

        struct appdata
        {
            float4 vertex : POSITION;
            float3 normal : NORMAL;
            float4 tangent : TANGENT;
            float2 uv : TEXCOORD0;
            uint instanceID : SV_InstanceID;
        };

        struct v2f
        {
            float4 pos : SV_POSITION;
            float2 uv : TEXCOORD0;
            float3 worldPos : TEXCOORD1;
            float3 worldNormal : TEXCOORD2;
            float4 worldTangent : TEXCOORD3;
            float3 localPos : TEXCOORD4;
            float4 state : TEXCOORD5;
            float3 objectIndex : TEXCOORD6;
            float4 buildingColor : TEXCOORD7;
            float4 lightUV : TEXCOORD8;
            #if defined(SHADOWS_SCREEN) || (defined(SHADOWS_DEPTH) && defined(SPOT)) || defined(SHADOWS_CUBE)
                SHADOW_COORDS(9)
            #endif
            UNITY_FOG_COORDS(10)
        };

        float3 SafeNormalize(float3 v, float3 fallback)
        {
            float lenSq = dot(v, v);
            return (lenSq > 1e-8) ? v * rsqrt(lenSq) : fallback;
        }

        // Every pass, including ShadowCaster, uses this deformation and affine transform.
        void TransformBuilding(inout appdata v, BuildingLodInstance inst,
            out float3 worldPos, out float3 worldNormal, out float4 worldTangent)
        {
            if (v.vertex.y < -0.05)
                v.vertex.y *= max(1.0, inst.state.w);
            float4x4 objectToWorld = float4x4(inst.m0, inst.m1, inst.m2, float4(0, 0, 0, 1));
            float3x3 normalToWorld = float3x3(inst.m0.xyz, inst.m1.xyz, inst.m2.xyz);
            worldPos = mul(objectToWorld, v.vertex).xyz;
            worldNormal = SafeNormalize(mul(normalToWorld, v.normal), float3(0, 1, 0));
            worldTangent = float4(SafeNormalize(mul(normalToWorld, v.tangent.xyz), float3(0, 0, 0)), v.tangent.w);
        }

        // Lean PrePassBase vertex/fragment pipeline: zero _ObjectColorMap, _MainTex, damage, lightUV, shadow, or fog work.
        struct v2fPrePass
        {
            float4 pos : SV_POSITION;
            float2 uv : TEXCOORD0;
            float3 worldNormal : TEXCOORD1;
            float4 worldTangent : TEXCOORD2;
            float localY : TEXCOORD3;
        };

        v2fPrePass vertPrePassBase(appdata v)
        {
            v2fPrePass o;
            UNITY_INITIALIZE_OUTPUT(v2fPrePass, o);
            BuildingLodInstance inst = _CS1BuildingLodInstances[v.instanceID + (uint)(_CS1BldBaseInstance + 0.5)];
            float3 wPos;
            TransformBuilding(v, inst, wPos, o.worldNormal, o.worldTangent);
            o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1));
            o.uv = v.uv;
            o.localY = v.vertex.y;
            return o;
        }

        v2f vert(appdata v)
        {
            v2f o;
            UNITY_INITIALIZE_OUTPUT(v2f, o);
            BuildingLodInstance inst = _CS1BuildingLodInstances[v.instanceID + (uint)(_CS1BldBaseInstance + 0.5)];
            TransformBuilding(v, inst, o.worldPos, o.worldNormal, o.worldTangent);
            o.pos = mul(UNITY_MATRIX_VP, float4(o.worldPos, 1));
            o.uv = v.uv;
            o.localPos = v.vertex.xyz;
            o.state = inst.state;
            o.objectIndex = float3(inst.objectIndex.xy, inst.objectIndex.w);
            // Match the vehicle tint convention. No additional gamma conversion of instance colors.
            o.buildingColor = inst.color;
            if (_HasObjectColorMap > 0.5)
                o.buildingColor.rgb = tex2Dlod(_ObjectColorMap, float4(inst.objectIndex.xy, 0, 0)).rgb;
            o.lightUV = ComputeScreenPos(o.pos);
            #if defined(SHADOWS_SCREEN)
                #if defined(UNITY_NO_SCREENSPACE_SHADOWS)
                    o._ShadowCoord = mul(unity_WorldToShadow[0], float4(o.worldPos, 1));
                #else
                    o._ShadowCoord = ComputeScreenPos(o.pos);
                #endif
            #endif
            UNITY_TRANSFER_FOG(o, o.pos);
            return o;
        }

        float3 ApplyXysNormal(float3 geoN, float4 geoT, float2 xy, float hasXys)
        {
            if (hasXys <= 0.5) return geoN;
            float sumRg = xy.x + xy.y;
            float isFlat = max(step(1.92, sumRg), 1.0 - step(0.04, sumRg));
            float tLenSq = dot(geoT.xyz, geoT.xyz);
            if (tLenSq <= 1e-6) return geoN;
            float3 t = geoT.xyz * rsqrt(tLenSq);
            t = SafeNormalize(t - geoN * dot(geoN, t), float3(1, 0, 0));
            float3 b = cross(geoN, t) * (geoT.w < 0.0 ? -1.0 : 1.0);
            float2 nxy = xy * 2.0 - 1.0;
            float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
            return SafeNormalize(lerp(t * nxy.x + b * nxy.y + geoN * nz, geoN, isFlat), geoN);
        }

        void ClipBuilding(float2 uv, float localY)
        {
            // ACI R is inverted alpha. Missing ACI and the foundation are always opaque.
            float2 uvDx = ddx(uv);
            float2 uvDy = ddy(uv);
            if (_HasAciMap > 0.5 && localY > -0.01)
                clip((1.0 - tex2Dgrad(_ACIMap, uv, uvDx, uvDy).r) - 0.5);
        }

        float BuildingHash(float3 p)
        {
            return frac(sin(dot(p, float3(12.9898, 78.233, 37.719))) * 43758.5453);
        }

        half3 BuildingEmission(half3 texRgb, float illum, v2f i)
        {
            // Neon/sign pixels remain on in daylight, scaled proportionally above 1 DXT1 step (1/31 = 0.032).
            if (illum > 0.04 && illum <= 0.475)
            {
                float neon = saturate((illum - 0.04) / 0.435);
                return texRgb * (neon * 2.0);
            }
            // m_lodAciAtlas is DXT1 (5-bit B, step 0.0323): neutral 192/255 (0.753) quantizes to 23/31 (0.742) or 24/31 (0.774).
            // winDist <= 0.0213 stays strictly 0.000; smoothstep(0.048, 0.095) recovers genuine lit windows.
            if (illum < 0.502)
                return half3(0, 0, 0);
            float winDist = abs(illum - 0.753);
            float winStrength = smoothstep(0.048, 0.095, winDist);
            if (winStrength <= 0.001)
                return half3(0, 0, 0);
            [branch]
            if (_CS1BldNightFactor <= 0.001)
                return half3(0, 0, 0);
            float upperHeight = max(0.1, _FloorParams.z);
            float floorIdx = (i.localPos.y < _FloorParams.y) ? 0.0 :
                1.0 + floor((i.localPos.y - _FloorParams.y) / upperHeight);
            float aboveFirstFloor = step(_FloorParams.x, i.localPos.y);
            // Hash per-window group encoded in illum + floor + building ID so panes never slice diagonally.
            // Do NOT gate on m_productionState (objectIndex.z): CS1 uses it as a wrapping animation phase, not a powered flag.
            float winGroup = floor(illum * 24.0 + 0.5);
            float seed = BuildingHash(float3(i.objectIndex.xy * 4096.0, floorIdx));
            float randomOn = BuildingHash(float3(winGroup, floorIdx, seed * 31.0));
            float on = step(randomOn, 0.78) * saturate(_CS1BldNightFactor) * aboveFirstFloor;
            half3 interior = half3(1.0, 0.78, 0.48);
            if (_HasBuildingGlobals > 0.5)
                interior = tex2Dlod(_BuildingLightColorPalette, float4(seed, 0.5, 0.0, 0.0)).rgb;
            return max(texRgb, half3(0.62, 0.62, 0.62)) * interior * (on * winStrength * 1.85);
        }

        struct BuildingSurface
        {
            half3 diffuse;
            half3 specular;
            half3 emission;
            float3 normal;
            float spec;
            float smoothness;
        };

        BuildingSurface EvaluateBuilding(v2f i)
        {
            BuildingSurface s;
            float isBase = step(i.localPos.y, -0.01);
            half3 baseAlbedo;
            float2 normalXY;
            float hasNormal;
            s.normal = SafeNormalize(i.worldNormal, float3(0, 1, 0));
            s.emission = half3(0, 0, 0);
            float2 baseUV = float2(i.localPos.x + i.localPos.z, i.localPos.y) * 0.25;
            float2 baseDx = ddx(baseUV);
            float2 baseDy = ddy(baseUV);
            float2 uvDx = ddx(i.uv);
            float2 uvDy = ddy(i.uv);
            if (isBase > 0.5)
            {
                // Negative skirt UVs never reach the body atlas. Tile foundation in local space.
                baseAlbedo = half3(0.36, 0.34, 0.30);
                normalXY = float2(0.5, 0.5);
                hasNormal = 0.0;
                if (_HasBuildingBase > 0.5)
                {
                    baseAlbedo = tex2Dgrad(_BuildingBaseDiffuse, baseUV, baseDx, baseDy).rgb;
                    // Keep hasNormal = 0.0 to avoid UnpackNormal format mismatch on _BuildingBaseNormal.
                }
                s.spec = 0.08;
            }
            else
            {
                half4 tex = tex2Dgrad(_MainTex, i.uv, uvDx, uvDy);
                float4 xys = (_HasXysMap > 0.5) ? tex2Dgrad(_XYSMap, i.uv, uvDx, uvDy) : float4(0.5, 0.5, 0.85, 1.0);
                float4 aci = (_HasAciMap > 0.5) ? tex2Dgrad(_ACIMap, i.uv, uvDx, uvDy) : float4(0, 1, 0, 1);
                clip((1.0 - aci.r) - 0.5);
                float colorMask = saturate(1.0 - aci.g);
                baseAlbedo = lerp(tex.rgb, tex.rgb * i.buildingColor.rgb, colorMask);
                s.spec = (_HasXysMap > 0.5) ? saturate(1.0 - xys.b) : 0.15;
                normalXY = xys.rg;
                hasNormal = _HasXysMap;
                s.emission = BuildingEmission(tex.rgb, aci.b, i);
            }
            float2 damageUV = i.localPos.xz * 0.0625 + i.localPos.yy * 0.03125;
            float2 damageDx = ddx(damageUV);
            float2 damageDy = ddy(damageUV);
            [branch]
            if (i.state.x > 0.001 || i.state.z > 0.001)
            {
                half3 burned = baseAlbedo * half3(0.22, 0.19, 0.16);
                half3 abandoned = baseAlbedo * half3(0.60, 0.65, 0.53);
                if (_HasBuildingGlobals > 0.5)
                {
                    half3 bTex = tex2Dgrad(_BuildingBurnedDiffuse, damageUV, damageDx, damageDy).rgb;
                    half3 aTex = tex2Dgrad(_BuildingAbandonedDiffuse, damageUV, damageDx, damageDy).rgb;
                    baseAlbedo = lerp(baseAlbedo, baseAlbedo * aTex * 1.4, saturate(i.state.z) * 0.75);
                    baseAlbedo = lerp(baseAlbedo, bTex * 0.85, saturate(i.state.x) * 0.85);
                }
                else
                {
                    baseAlbedo = lerp(baseAlbedo, abandoned, saturate(i.state.z));
                    baseAlbedo = lerp(baseAlbedo, burned, saturate(i.state.x));
                }
                s.emission *= (1.0 - saturate(i.state.x)) * (1.0 - saturate(i.state.z));
            }
            s.normal = ApplyXysNormal(s.normal, i.worldTangent, normalXY, hasNormal);
            s.diffuse = baseAlbedo * saturate(1.0 - s.spec * 0.85);
            s.specular = lerp(half3(1, 1, 1), baseAlbedo, 0.25) * (s.spec * 0.22);
            s.smoothness = clamp(0.15 + s.spec * 0.75, 0.05, 0.92);
            return s;
        }
        ENDCG

        Pass
        {
            Name "PREPASSBASE"
            Tags { "LightMode"="PrePassBase" }
            CGPROGRAM
            #pragma vertex vertPrePassBase
            #pragma fragment fragPrePassBase
            #pragma target 4.5
            #pragma only_renderers d3d11
            fixed4 fragPrePassBase(v2fPrePass i) : SV_Target
            {
                float3 geoN = SafeNormalize(i.worldNormal, float3(0, 1, 0));
                float spec = 0.08;
                float2 normalXY = float2(0.5, 0.5);
                float hasNormal = 0.0;
                float2 uvDx = ddx(i.uv);
                float2 uvDy = ddy(i.uv);
                if (i.localY > -0.01)
                {
                    if (_HasAciMap > 0.5)
                        clip((1.0 - tex2Dgrad(_ACIMap, i.uv, uvDx, uvDy).r) - 0.5);
                    if (_HasXysMap > 0.5)
                    {
                        float4 xys = tex2Dgrad(_XYSMap, i.uv, uvDx, uvDy);
                        spec = saturate(1.0 - xys.b);
                        normalXY = xys.rg;
                        hasNormal = 1.0;
                    }
                    else
                    {
                        spec = 0.15;
                    }
                }
                float3 n = ApplyXysNormal(geoN, i.worldTangent, normalXY, hasNormal);
                float sm = clamp(0.15 + spec * 0.75, 0.05, 0.92);
                return fixed4(n * 0.5 + 0.5, sm);
            }
            ENDCG
        }

        Pass
        {
            Name "PREPASSFINAL"
            Tags { "LightMode"="PrePassFinal" }
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 4.5
            #pragma only_renderers d3d11
            #pragma multi_compile_prepassfinal
            #pragma multi_compile_fog
            half4 frag(v2f i) : SV_Target
            {
                BuildingSurface s = EvaluateBuilding(i);
                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif
                half3 ambient = max(half3(0, 0, 0), ShadeSH9(half4(s.normal, 1))) * 0.58;
                half3 col = s.diffuse * (light.rgb + ambient) + ambient * (s.spec * s.spec * 0.15)
                    + light.rgb * light.a * s.specular * (0.35 / 0.22) + s.emission;
                UNITY_APPLY_FOG(i.fogCoord, col);
                #if defined(UNITY_HDR_ON)
                    return half4(max(half3(0, 0, 0), col), 1);
                #else
                    return half4(saturate(col), 1);
                #endif
            }
            ENDCG
        }

        Pass
        {
            Name "DEFERRED"
            Tags { "LightMode"="Deferred" }
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 4.5
            #pragma only_renderers d3d11
            #pragma multi_compile ___ UNITY_HDR_ON
            void frag(v2f i, out half4 outDiffuse : SV_Target0,
                out half4 outSpecSmoothness : SV_Target1, out half4 outNormal : SV_Target2,
                out half4 outEmission : SV_Target3)
            {
                BuildingSurface s = EvaluateBuilding(i);
                half3 ambient = max(half3(0, 0, 0), ShadeSH9(half4(s.normal, 1))) * 0.58;
                outDiffuse = half4(s.diffuse, 1);
                outSpecSmoothness = half4(s.specular, s.smoothness);
                outNormal = half4(s.normal * 0.5 + 0.5, 1);
                half3 em = s.diffuse * ambient + ambient * (s.spec * s.spec * 0.15) + s.emission;
                #ifndef UNITY_HDR_ON
                    em = exp2(-em);
                #endif
                outEmission = half4(em, 1);
            }
            ENDCG
        }

        Pass
        {
            Name "FORWARDBASE"
            Tags { "LightMode"="ForwardBase" }
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 4.5
            #pragma only_renderers d3d11
            #pragma multi_compile_fwdbase
            #pragma multi_compile_fog
            half4 frag(v2f i) : SV_Target
            {
                BuildingSurface s = EvaluateBuilding(i);
                float3 lDir = SafeNormalize(_WorldSpaceLightPos0.xyz, float3(0, 1, 0));
                float3 vDir = SafeNormalize(_WorldSpaceCameraPos.xyz - i.worldPos, float3(0, 1, 0));
                float3 hDir = SafeNormalize(lDir + vDir, float3(0, 1, 0));
                float ndl = max(0.0, dot(s.normal, lDir));
                float specTerm = pow(max(0.0, dot(s.normal, hDir)), clamp(12.0 + s.spec * 96.0, 8.0, 128.0));
                half shadow = SHADOW_ATTENUATION(i);
                half3 ambient = max(half3(0, 0, 0), ShadeSH9(half4(s.normal, 1))) * 0.58;
                half3 col = s.diffuse * (ambient + _LightColor0.rgb * ndl * shadow)
                    + ambient * (s.spec * s.spec * 0.15)
                    + _LightColor0.rgb * s.specular * (specTerm * shadow * (0.35 / 0.22)) + s.emission;
                UNITY_APPLY_FOG(i.fogCoord, col);
                return half4(max(half3(0, 0, 0), col), 1);
            }
            ENDCG
        }

        Pass
        {
            Name "SHADOWCASTER"
            Tags { "LightMode"="ShadowCaster" }
            CGPROGRAM
            #pragma vertex vertShadow
            #pragma fragment fragShadow
            #pragma target 4.5
            #pragma only_renderers d3d11
            #pragma multi_compile_shadowcaster
            struct v2fShadow
            {
                V2F_SHADOW_CASTER;
                float2 uv : TEXCOORD1;
                float localY : TEXCOORD2;
            };
            v2fShadow vertShadow(appdata v)
            {
                v2fShadow o;
                UNITY_INITIALIZE_OUTPUT(v2fShadow, o);
                BuildingLodInstance inst = _CS1BuildingLodInstances[v.instanceID + (uint)(_CS1BldBaseInstance + 0.5)];
                float3 wPos, wNrm;
                float4 wTangent;
                TransformBuilding(v, inst, wPos, wNrm, wTangent);
                o.uv = v.uv;
                o.localY = v.vertex.y;
                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1));
                #else
                    float3 lightDir = SafeNormalize(UnityWorldSpaceLightDir(wPos), float3(0, 1, 0));
                    float cosAngle = clamp(dot(wNrm, lightDir), -1.0, 1.0);
                    wPos -= wNrm * (unity_LightShadowBias.z * sqrt(max(0.0, 1.0 - cosAngle * cosAngle)));
                    float4 clipPos = mul(UNITY_MATRIX_VP, float4(wPos, 1));
                    // Apply depth bias explicitly after world-space normal bias. No object matrix helpers.
                    #if defined(UNITY_REVERSED_Z)
                        clipPos.z += max(-1.0, min(unity_LightShadowBias.x / clipPos.w, 0.0));
                        float nearZ = min(clipPos.z, clipPos.w * UNITY_NEAR_CLIP_VALUE);
                    #else
                        clipPos.z += saturate(unity_LightShadowBias.x / clipPos.w);
                        float nearZ = max(clipPos.z, clipPos.w * UNITY_NEAR_CLIP_VALUE);
                    #endif
                    clipPos.z = lerp(clipPos.z, nearZ, unity_LightShadowBias.y);
                    o.pos = clipPos;
                #endif
                return o;
            }
            float4 fragShadow(v2fShadow i) : SV_Target
            {
                ClipBuilding(i.uv, i.localY);
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
