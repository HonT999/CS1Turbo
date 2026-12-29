// Clean-room Unity 5.6.7f1 DX11 instanced vehicle LOD shader (DrawMeshInstancedIndirect).
// Verified against CS1 Assembly-CSharp.dll IL (Vehicle.RenderLod, VehicleInfoBase.InitMeshData,
// AssetImporterTextureLoader.BuildTexture / CombineChannels, DayNightProperties.Refresh):
//   - m_lodMeshCombined1 carries atlas-remapped UVs, local vertices/normals/tangents.
//   - m_lodTransforms[i] is a pure 3x4 affine Matrix4x4 (Vehicle.Flags.Inverted uses scale=(-1,1,-1)
//     with det=+1 and already swaps lightState (x,y,z,w) -> (y,x,w,z)).
//   - _XYSMap: RG = straight tangent-space normal XY, B = INVERTED specular (spec = 1 - xys.b).
//   - _ACIMap: R = inverted alpha (vehicles are opaque), G = INVERTED colorMask (1 - aci.g),
//              B = STRAIGHT illumination (~0.502 neutral, >0.55 head/tail/brake, <0.45 blinkers / train windows).
//   - _CS1VehNightFactor: 0=day, 1=night (computed from LightSystem.m_DayLightIntensity).
//   - ShadowCaster computes normal-offset bias explicitly in world space and projects via UNITY_MATRIX_VP
//     (avoids stale unity_ObjectToWorld inside Unity 5.6 UnityClipSpaceShadowCasterPos).
// No vanilla or third-party shader source copied.
Shader "CS1Turbo/VehicleLodInstancedIndirect"
{
    Properties
    {
        _MainTex ("Atlas Diffuse (RGB)", 2D) = "white" {}
        _XYSMap ("Atlas XYS (NormalXY / InvSpecular)", 2D) = "white" {}
        _HasXysMap ("Has XYS Map", Float) = 0
        _ACIMap ("Atlas ACI (InvAlpha / InvColorMask / Illum)", 2D) = "gray" {}
        _HasAciMap ("Has ACI Map", Float) = 0
        _IsTrainShader ("Is Train Shader", Float) = 0
    }
    SubShader
    {
        Tags { "Queue"="Geometry" "RenderType"="Opaque" }
        LOD 200
        Cull Back
        ZWrite On

        Pass
        {
            Name "PREPASSBASE"
            Tags { "LightMode"="PrePassBase" }

            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 4.5
            #include "UnityCG.cginc"

            struct CS1VehicleLodInstanceData
            {
                float4 row0;
                float4 row1;
                float4 row2;
                float4 lightState;
                float4 colorBlink;
            };

            StructuredBuffer<CS1VehicleLodInstanceData> _CS1VehicleLodInstances;
            sampler2D _XYSMap;
            float _HasXysMap;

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
                float3 worldNormal : TEXCOORD1;
                float4 worldTangent : TEXCOORD2;
            };

            float3 SafeNormalize(float3 v, float3 fallback)
            {
                float lenSq = dot(v, v);
                return (lenSq > 1e-8) ? (v * rsqrt(lenSq)) : fallback;
            }

            float3 ApplyXysNormal(float3 geoN, float4 geoT, float2 xy, float hasXys)
            {
                if (hasXys <= 0.5) return geoN;
                float sumRg = xy.x + xy.y;
                float isFlat = max(step(1.92, sumRg), 1.0 - step(0.04, sumRg));
                float tLenSq = dot(geoT.xyz, geoT.xyz);
                if (tLenSq <= 1e-6) return geoN;
                float3 t = geoT.xyz * rsqrt(tLenSq);
                t = SafeNormalize(t - geoN * dot(geoN, t), float3(1.0, 0.0, 0.0));
                float3 b = cross(geoN, t) * (geoT.w < 0.0 ? -1.0 : 1.0);
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 perturbed = SafeNormalize(t * nxy.x + b * nxy.y + geoN * nz, geoN);
                return normalize(lerp(perturbed, geoN, isFlat));
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1VehicleLodInstanceData inst = _CS1VehicleLodInstances[v.instanceID];
                float3 p = v.vertex.xyz;
                float3 wPos = float3(
                    dot(inst.row0.xyz, p) + inst.row0.w,
                    dot(inst.row1.xyz, p) + inst.row1.w,
                    dot(inst.row2.xyz, p) + inst.row2.w);
                float3 wnRaw = float3(
                    dot(inst.row0.xyz, v.normal),
                    dot(inst.row1.xyz, v.normal),
                    dot(inst.row2.xyz, v.normal));
                float3 wtRaw = float3(
                    dot(inst.row0.xyz, v.tangent.xyz),
                    dot(inst.row1.xyz, v.tangent.xyz),
                    dot(inst.row2.xyz, v.tangent.xyz));
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = v.uv;
                o.worldNormal = SafeNormalize(wnRaw, float3(0.0, 1.0, 0.0));
                o.worldTangent = float4(SafeNormalize(wtRaw, float3(0.0, 0.0, 0.0)), v.tangent.w);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 xys = tex2D(_XYSMap, i.uv);
                float3 wn = ApplyXysNormal(SafeNormalize(i.worldNormal, float3(0.0, 1.0, 0.0)), i.worldTangent, xys.rg, _HasXysMap);
                float spec = (_HasXysMap > 0.5) ? saturate(1.0 - xys.b) : 0.15;
                return fixed4(wn * 0.5 + 0.5, clamp(0.15 + spec * 0.75, 0.05, 0.92));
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
            #pragma multi_compile_prepassfinal
            #pragma multi_compile_fog
            #include "UnityCG.cginc"

            struct CS1VehicleLodInstanceData
            {
                float4 row0;
                float4 row1;
                float4 row2;
                float4 lightState;
                float4 colorBlink;
            };

            StructuredBuffer<CS1VehicleLodInstanceData> _CS1VehicleLodInstances;
            sampler2D _MainTex;
            sampler2D _XYSMap;
            float _HasXysMap;
            sampler2D _ACIMap;
            float _HasAciMap;
            float _IsTrainShader;
            float _CS1VehNightFactor;
            sampler2D _LightBuffer;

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
                float4 lightUV : TEXCOORD1;
                float3 worldNormal : TEXCOORD2;
                float4 worldTangent : TEXCOORD3;
                float3 localPos : TEXCOORD4;
                float4 lightState : TEXCOORD5;
                float4 colorBlink : TEXCOORD6;
                UNITY_FOG_COORDS(7)
            };

            float3 SafeNormalize(float3 v, float3 fallback)
            {
                float lenSq = dot(v, v);
                return (lenSq > 1e-8) ? (v * rsqrt(lenSq)) : fallback;
            }

            float3 ApplyXysNormal(float3 geoN, float4 geoT, float2 xy, float hasXys)
            {
                if (hasXys <= 0.5) return geoN;
                float sumRg = xy.x + xy.y;
                float isFlat = max(step(1.92, sumRg), 1.0 - step(0.04, sumRg));
                float tLenSq = dot(geoT.xyz, geoT.xyz);
                if (tLenSq <= 1e-6) return geoN;
                float3 t = geoT.xyz * rsqrt(tLenSq);
                t = SafeNormalize(t - geoN * dot(geoN, t), float3(1.0, 0.0, 0.0));
                float3 b = cross(geoN, t) * (geoT.w < 0.0 ? -1.0 : 1.0);
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 perturbed = SafeNormalize(t * nxy.x + b * nxy.y + geoN * nz, geoN);
                return normalize(lerp(perturbed, geoN, isFlat));
            }

            half3 ComputeVehicleEmission(half3 texRgb, float illum, float3 localPos, float4 lightState, float blinkState)
            {
                float posMask = saturate((illum - 0.55) / 0.45);
                float negMask = saturate((0.45 - illum) / 0.45);
                float frontMask = step(0.0, localPos.z);
                float leftMask = step(localPos.x, 0.0);
                if (_IsTrainShader < 0.5)
                {
                    float headActive = saturate(lightState.x * 0.2) * lerp(0.05, 1.0, _CS1VehNightFactor);
                    float isBraking = saturate((lightState.y - 1.0) * 0.25);
                    float tailNight = saturate(lightState.y * 0.5) * _CS1VehNightFactor;
                    float rearActive = max(isBraking, tailNight);
                    float blinkerActive = saturate(lerp(lightState.w, lightState.z, leftMask) * 0.2);
                    float sirenOn = step(0.5, blinkState);
                    float sirenWave = step(0.0, sin(_Time.y * blinkState * 1.5 + leftMask * 3.14159));
                    float sirenActive = sirenOn * sirenWave;
                    half3 emHead = max(texRgb, half3(0.85, 0.82, 0.72)) * headActive * 1.6;
                    half3 emRear = lerp(texRgb, half3(0.95, 0.10, 0.05), 0.70) * rearActive * lerp(1.0, 2.0, isBraking);
                    half3 emNeg = lerp(texRgb, half3(0.98, 0.58, 0.05), 0.70) * max(blinkerActive, sirenActive) * 1.8;
                    return posMask * lerp(emRear, emHead, frontMask) + negMask * emNeg;
                }
                else
                {
                    float frontTrain = saturate(lightState.x * 0.2) * lerp(0.15, 1.0, _CS1VehNightFactor);
                    float rearTrain = saturate(lightState.y * 0.2) * lerp(0.15, 1.0, _CS1VehNightFactor);
                    half3 emCab = max(texRgb, half3(0.90, 0.86, 0.74)) * lerp(rearTrain, frontTrain, frontMask) * 1.6;
                    half3 emWin = max(texRgb, half3(0.95, 0.88, 0.68)) * _CS1VehNightFactor * 0.95;
                    return posMask * emCab + negMask * emWin;
                }
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1VehicleLodInstanceData inst = _CS1VehicleLodInstances[v.instanceID];
                float3 p = v.vertex.xyz;
                float3 wPos = float3(
                    dot(inst.row0.xyz, p) + inst.row0.w,
                    dot(inst.row1.xyz, p) + inst.row1.w,
                    dot(inst.row2.xyz, p) + inst.row2.w);
                float3 wnRaw = float3(
                    dot(inst.row0.xyz, v.normal),
                    dot(inst.row1.xyz, v.normal),
                    dot(inst.row2.xyz, v.normal));
                float3 wtRaw = float3(
                    dot(inst.row0.xyz, v.tangent.xyz),
                    dot(inst.row1.xyz, v.tangent.xyz),
                    dot(inst.row2.xyz, v.tangent.xyz));
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = v.uv;
                o.lightUV = ComputeScreenPos(o.pos);
                o.worldNormal = SafeNormalize(wnRaw, float3(0.0, 1.0, 0.0));
                o.worldTangent = float4(SafeNormalize(wtRaw, float3(0.0, 0.0, 0.0)), v.tangent.w);
                o.localPos = p;
                o.lightState = inst.lightState;
                o.colorBlink = inst.colorBlink;
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xys = tex2D(_XYSMap, i.uv);
                fixed4 aci = tex2D(_ACIMap, i.uv);

                float3 wn = ApplyXysNormal(SafeNormalize(i.worldNormal, float3(0.0, 1.0, 0.0)), i.worldTangent, xys.rg, _HasXysMap);
                float spec = (_HasXysMap > 0.5) ? saturate(1.0 - xys.b) : 0.15;
                float colorMask = (_HasAciMap > 0.5) ? saturate(1.0 - aci.g) : 0.0;
                float illum = (_HasAciMap > 0.5) ? aci.b : 0.5;

                half3 baseAlbedo = lerp(tex.rgb, tex.rgb * i.colorBlink.rgb, colorMask);
                half3 diffuseAlbedo = baseAlbedo * saturate(1.0 - spec * 0.85);
                half3 emission = ComputeVehicleEmission(tex.rgb, illum, i.localPos, i.lightState, i.colorBlink.a);

                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif

                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                half3 envRefl = ambient * (spec * spec * 0.25);
                half3 specContrib = light.rgb * (light.a * spec * 0.35);
                half3 col = diffuseAlbedo * (light.rgb + ambient) + envRefl + specContrib + emission;
                UNITY_APPLY_FOG(i.fogCoord, col);
                #if defined(UNITY_HDR_ON)
                    return half4(max(half3(0.0, 0.0, 0.0), col), 1.0);
                #else
                    return fixed4(saturate(col), 1.0);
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
            #pragma multi_compile ___ UNITY_HDR_ON
            #include "UnityCG.cginc"

            struct CS1VehicleLodInstanceData
            {
                float4 row0;
                float4 row1;
                float4 row2;
                float4 lightState;
                float4 colorBlink;
            };

            StructuredBuffer<CS1VehicleLodInstanceData> _CS1VehicleLodInstances;
            sampler2D _MainTex;
            sampler2D _XYSMap;
            float _HasXysMap;
            sampler2D _ACIMap;
            float _HasAciMap;
            float _IsTrainShader;
            float _CS1VehNightFactor;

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
                float3 worldNormal : TEXCOORD1;
                float4 worldTangent : TEXCOORD2;
                float3 localPos : TEXCOORD3;
                float4 lightState : TEXCOORD4;
                float4 colorBlink : TEXCOORD5;
            };

            float3 SafeNormalize(float3 v, float3 fallback)
            {
                float lenSq = dot(v, v);
                return (lenSq > 1e-8) ? (v * rsqrt(lenSq)) : fallback;
            }

            float3 ApplyXysNormal(float3 geoN, float4 geoT, float2 xy, float hasXys)
            {
                if (hasXys <= 0.5) return geoN;
                float sumRg = xy.x + xy.y;
                float isFlat = max(step(1.92, sumRg), 1.0 - step(0.04, sumRg));
                float tLenSq = dot(geoT.xyz, geoT.xyz);
                if (tLenSq <= 1e-6) return geoN;
                float3 t = geoT.xyz * rsqrt(tLenSq);
                t = SafeNormalize(t - geoN * dot(geoN, t), float3(1.0, 0.0, 0.0));
                float3 b = cross(geoN, t) * (geoT.w < 0.0 ? -1.0 : 1.0);
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 perturbed = SafeNormalize(t * nxy.x + b * nxy.y + geoN * nz, geoN);
                return normalize(lerp(perturbed, geoN, isFlat));
            }

            half3 ComputeVehicleEmission(half3 texRgb, float illum, float3 localPos, float4 lightState, float blinkState)
            {
                float posMask = saturate((illum - 0.55) / 0.45);
                float negMask = saturate((0.45 - illum) / 0.45);
                float frontMask = step(0.0, localPos.z);
                float leftMask = step(localPos.x, 0.0);
                if (_IsTrainShader < 0.5)
                {
                    float headActive = saturate(lightState.x * 0.2) * lerp(0.05, 1.0, _CS1VehNightFactor);
                    float isBraking = saturate((lightState.y - 1.0) * 0.25);
                    float tailNight = saturate(lightState.y * 0.5) * _CS1VehNightFactor;
                    float rearActive = max(isBraking, tailNight);
                    float blinkerActive = saturate(lerp(lightState.w, lightState.z, leftMask) * 0.2);
                    float sirenOn = step(0.5, blinkState);
                    float sirenWave = step(0.0, sin(_Time.y * blinkState * 1.5 + leftMask * 3.14159));
                    float sirenActive = sirenOn * sirenWave;
                    half3 emHead = max(texRgb, half3(0.85, 0.82, 0.72)) * headActive * 1.6;
                    half3 emRear = lerp(texRgb, half3(0.95, 0.10, 0.05), 0.70) * rearActive * lerp(1.0, 2.0, isBraking);
                    half3 emNeg = lerp(texRgb, half3(0.98, 0.58, 0.05), 0.70) * max(blinkerActive, sirenActive) * 1.8;
                    return posMask * lerp(emRear, emHead, frontMask) + negMask * emNeg;
                }
                else
                {
                    float frontTrain = saturate(lightState.x * 0.2) * lerp(0.15, 1.0, _CS1VehNightFactor);
                    float rearTrain = saturate(lightState.y * 0.2) * lerp(0.15, 1.0, _CS1VehNightFactor);
                    half3 emCab = max(texRgb, half3(0.90, 0.86, 0.74)) * lerp(rearTrain, frontTrain, frontMask) * 1.6;
                    half3 emWin = max(texRgb, half3(0.95, 0.88, 0.68)) * _CS1VehNightFactor * 0.95;
                    return posMask * emCab + negMask * emWin;
                }
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1VehicleLodInstanceData inst = _CS1VehicleLodInstances[v.instanceID];
                float3 p = v.vertex.xyz;
                float3 wPos = float3(
                    dot(inst.row0.xyz, p) + inst.row0.w,
                    dot(inst.row1.xyz, p) + inst.row1.w,
                    dot(inst.row2.xyz, p) + inst.row2.w);
                float3 wnRaw = float3(
                    dot(inst.row0.xyz, v.normal),
                    dot(inst.row1.xyz, v.normal),
                    dot(inst.row2.xyz, v.normal));
                float3 wtRaw = float3(
                    dot(inst.row0.xyz, v.tangent.xyz),
                    dot(inst.row1.xyz, v.tangent.xyz),
                    dot(inst.row2.xyz, v.tangent.xyz));
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = v.uv;
                o.worldNormal = SafeNormalize(wnRaw, float3(0.0, 1.0, 0.0));
                o.worldTangent = float4(SafeNormalize(wtRaw, float3(0.0, 0.0, 0.0)), v.tangent.w);
                o.localPos = p;
                o.lightState = inst.lightState;
                o.colorBlink = inst.colorBlink;
                return o;
            }

            void frag(
                v2f i,
                out half4 outDiffuse : SV_Target0,
                out half4 outSpecSmoothness : SV_Target1,
                out half4 outNormal : SV_Target2,
                out half4 outEmission : SV_Target3)
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xys = tex2D(_XYSMap, i.uv);
                fixed4 aci = tex2D(_ACIMap, i.uv);

                float3 wn = ApplyXysNormal(SafeNormalize(i.worldNormal, float3(0.0, 1.0, 0.0)), i.worldTangent, xys.rg, _HasXysMap);
                float spec = (_HasXysMap > 0.5) ? saturate(1.0 - xys.b) : 0.15;
                float colorMask = (_HasAciMap > 0.5) ? saturate(1.0 - aci.g) : 0.0;
                float illum = (_HasAciMap > 0.5) ? aci.b : 0.5;

                half3 baseAlbedo = lerp(tex.rgb, tex.rgb * i.colorBlink.rgb, colorMask);
                half3 diffuseAlbedo = baseAlbedo * saturate(1.0 - spec * 0.85);
                half3 emission = ComputeVehicleEmission(tex.rgb, illum, i.localPos, i.lightState, i.colorBlink.a);
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));

                outDiffuse = half4(diffuseAlbedo, 1.0);
                outSpecSmoothness = half4(spec * 0.22, spec * 0.22, spec * 0.22, clamp(0.15 + spec * 0.75, 0.05, 0.92));
                outNormal = half4(wn * 0.5 + 0.5, 1.0);
                half3 em = diffuseAlbedo * ambient + ambient * (spec * spec * 0.25) + emission;
                #ifndef UNITY_HDR_ON
                    em = exp2(-em);
                #endif
                outEmission = half4(em, 1.0);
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
            #pragma multi_compile_fwdbase
            #pragma multi_compile_fog
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "AutoLight.cginc"

            struct CS1VehicleLodInstanceData
            {
                float4 row0;
                float4 row1;
                float4 row2;
                float4 lightState;
                float4 colorBlink;
            };

            StructuredBuffer<CS1VehicleLodInstanceData> _CS1VehicleLodInstances;
            sampler2D _MainTex;
            sampler2D _XYSMap;
            float _HasXysMap;
            sampler2D _ACIMap;
            float _HasAciMap;
            float _IsTrainShader;
            float _CS1VehNightFactor;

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
                float4 lightState : TEXCOORD5;
                float4 colorBlink : TEXCOORD6;
                SHADOW_COORDS(7)
                UNITY_FOG_COORDS(8)
            };

            float3 SafeNormalize(float3 v, float3 fallback)
            {
                float lenSq = dot(v, v);
                return (lenSq > 1e-8) ? (v * rsqrt(lenSq)) : fallback;
            }

            float3 ApplyXysNormal(float3 geoN, float4 geoT, float2 xy, float hasXys)
            {
                if (hasXys <= 0.5) return geoN;
                float sumRg = xy.x + xy.y;
                float isFlat = max(step(1.92, sumRg), 1.0 - step(0.04, sumRg));
                float tLenSq = dot(geoT.xyz, geoT.xyz);
                if (tLenSq <= 1e-6) return geoN;
                float3 t = geoT.xyz * rsqrt(tLenSq);
                t = SafeNormalize(t - geoN * dot(geoN, t), float3(1.0, 0.0, 0.0));
                float3 b = cross(geoN, t) * (geoT.w < 0.0 ? -1.0 : 1.0);
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 perturbed = SafeNormalize(t * nxy.x + b * nxy.y + geoN * nz, geoN);
                return normalize(lerp(perturbed, geoN, isFlat));
            }

            half3 ComputeVehicleEmission(half3 texRgb, float illum, float3 localPos, float4 lightState, float blinkState)
            {
                float posMask = saturate((illum - 0.55) / 0.45);
                float negMask = saturate((0.45 - illum) / 0.45);
                float frontMask = step(0.0, localPos.z);
                float leftMask = step(localPos.x, 0.0);
                if (_IsTrainShader < 0.5)
                {
                    float headActive = saturate(lightState.x * 0.2) * lerp(0.05, 1.0, _CS1VehNightFactor);
                    float isBraking = saturate((lightState.y - 1.0) * 0.25);
                    float tailNight = saturate(lightState.y * 0.5) * _CS1VehNightFactor;
                    float rearActive = max(isBraking, tailNight);
                    float blinkerActive = saturate(lerp(lightState.w, lightState.z, leftMask) * 0.2);
                    float sirenOn = step(0.5, blinkState);
                    float sirenWave = step(0.0, sin(_Time.y * blinkState * 1.5 + leftMask * 3.14159));
                    float sirenActive = sirenOn * sirenWave;
                    half3 emHead = max(texRgb, half3(0.85, 0.82, 0.72)) * headActive * 1.6;
                    half3 emRear = lerp(texRgb, half3(0.95, 0.10, 0.05), 0.70) * rearActive * lerp(1.0, 2.0, isBraking);
                    half3 emNeg = lerp(texRgb, half3(0.98, 0.58, 0.05), 0.70) * max(blinkerActive, sirenActive) * 1.8;
                    return posMask * lerp(emRear, emHead, frontMask) + negMask * emNeg;
                }
                else
                {
                    float frontTrain = saturate(lightState.x * 0.2) * lerp(0.15, 1.0, _CS1VehNightFactor);
                    float rearTrain = saturate(lightState.y * 0.2) * lerp(0.15, 1.0, _CS1VehNightFactor);
                    half3 emCab = max(texRgb, half3(0.90, 0.86, 0.74)) * lerp(rearTrain, frontTrain, frontMask) * 1.6;
                    half3 emWin = max(texRgb, half3(0.95, 0.88, 0.68)) * _CS1VehNightFactor * 0.95;
                    return posMask * emCab + negMask * emWin;
                }
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1VehicleLodInstanceData inst = _CS1VehicleLodInstances[v.instanceID];
                float3 p = v.vertex.xyz;
                float3 wPos = float3(
                    dot(inst.row0.xyz, p) + inst.row0.w,
                    dot(inst.row1.xyz, p) + inst.row1.w,
                    dot(inst.row2.xyz, p) + inst.row2.w);
                float3 wnRaw = float3(
                    dot(inst.row0.xyz, v.normal),
                    dot(inst.row1.xyz, v.normal),
                    dot(inst.row2.xyz, v.normal));
                float3 wtRaw = float3(
                    dot(inst.row0.xyz, v.tangent.xyz),
                    dot(inst.row1.xyz, v.tangent.xyz),
                    dot(inst.row2.xyz, v.tangent.xyz));
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = v.uv;
                o.worldPos = wPos;
                o.worldNormal = SafeNormalize(wnRaw, float3(0.0, 1.0, 0.0));
                o.worldTangent = float4(SafeNormalize(wtRaw, float3(0.0, 0.0, 0.0)), v.tangent.w);
                o.localPos = p;
                o.lightState = inst.lightState;
                o.colorBlink = inst.colorBlink;
                #if defined(SHADOWS_SCREEN)
                    #if defined(UNITY_NO_SCREENSPACE_SHADOWS)
                        o._ShadowCoord = mul(unity_WorldToShadow[0], float4(wPos, 1.0));
                    #else
                        o._ShadowCoord = ComputeScreenPos(o.pos);
                    #endif
                #endif
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xys = tex2D(_XYSMap, i.uv);
                fixed4 aci = tex2D(_ACIMap, i.uv);

                float3 wn = ApplyXysNormal(SafeNormalize(i.worldNormal, float3(0.0, 1.0, 0.0)), i.worldTangent, xys.rg, _HasXysMap);
                float spec = (_HasXysMap > 0.5) ? saturate(1.0 - xys.b) : 0.15;
                float colorMask = (_HasAciMap > 0.5) ? saturate(1.0 - aci.g) : 0.0;
                float illum = (_HasAciMap > 0.5) ? aci.b : 0.5;

                half3 baseAlbedo = lerp(tex.rgb, tex.rgb * i.colorBlink.rgb, colorMask);
                half3 diffuseAlbedo = baseAlbedo * saturate(1.0 - spec * 0.85);
                half3 emission = ComputeVehicleEmission(tex.rgb, illum, i.localPos, i.lightState, i.colorBlink.a);

                float3 lDir = SafeNormalize(_WorldSpaceLightPos0.xyz, float3(0.0, 1.0, 0.0));
                float3 vDir = SafeNormalize(_WorldSpaceCameraPos.xyz - i.worldPos, float3(0.0, 1.0, 0.0));
                float3 hDir = SafeNormalize(lDir + vDir, float3(0.0, 1.0, 0.0));
                float ndl = max(0.0, dot(wn, lDir));
                float specTerm = pow(max(0.0, dot(wn, hDir)), clamp(12.0 + spec * 96.0, 8.0, 128.0)) * spec * 0.35;
                fixed shadow = SHADOW_ATTENUATION(i);
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                half3 envRefl = ambient * (spec * spec * 0.25);
                half3 col = diffuseAlbedo * (ambient + _LightColor0.rgb * ndl * shadow) + envRefl + _LightColor0.rgb * specTerm * shadow + emission;
                UNITY_APPLY_FOG(i.fogCoord, col);
                return half4(max(half3(0.0, 0.0, 0.0), col), 1.0);
            }
            ENDCG
        }

        Pass
        {
            Name "SHADOWCASTER"
            Tags { "LightMode"="ShadowCaster" }

            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 4.5
            #pragma multi_compile_shadowcaster
            #include "UnityCG.cginc"

            struct CS1VehicleLodInstanceData
            {
                float4 row0;
                float4 row1;
                float4 row2;
                float4 lightState;
                float4 colorBlink;
            };

            StructuredBuffer<CS1VehicleLodInstanceData> _CS1VehicleLodInstances;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                V2F_SHADOW_CASTER;
            };

            float3 SafeNormalize(float3 v, float3 fallback)
            {
                float lenSq = dot(v, v);
                return (lenSq > 1e-8) ? (v * rsqrt(lenSq)) : fallback;
            }

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                CS1VehicleLodInstanceData inst = _CS1VehicleLodInstances[v.instanceID];
                float3 p = v.vertex.xyz;
                float3 wPos = float3(
                    dot(inst.row0.xyz, p) + inst.row0.w,
                    dot(inst.row1.xyz, p) + inst.row1.w,
                    dot(inst.row2.xyz, p) + inst.row2.w);
                float3 wnRaw = float3(
                    dot(inst.row0.xyz, v.normal),
                    dot(inst.row1.xyz, v.normal),
                    dot(inst.row2.xyz, v.normal));
                float3 wNrm = SafeNormalize(wnRaw, float3(0.0, 1.0, 0.0));

                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
                    // Explicit world-space normal-offset bias + UNITY_MATRIX_VP to avoid Unity 5.6
                    // DrawMeshInstancedIndirect stale unity_ObjectToWorld in UnityClipSpaceShadowCasterPos().
                    float4 wp = float4(wPos, 1.0);
                    if (unity_LightShadowBias.z != 0.0)
                    {
                        float3 wl = SafeNormalize(UnityWorldSpaceLightDir(wp.xyz), float3(0.0, 1.0, 0.0));
                        float shadowCos = dot(wNrm, wl);
                        float shadowSine = sqrt(max(0.0, 1.0 - shadowCos * shadowCos));
                        wp.xyz -= wNrm * (unity_LightShadowBias.z * shadowSine);
                    }
                    float4 clipPos = mul(UNITY_MATRIX_VP, wp);
                    o.pos = UnityApplyLinearShadowBias(clipPos);
                #endif
                return o;
            }

            float4 frag(v2f i) : SV_Target
            {
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
