// Clean-room Unity 5.6.7f1 DX11 instanced tree LOD shader (CS1 m_lodMesh1 impostor billboard).
// Verified against CS1 Assembly-CSharp.dll IL (TreeInfo.SetRenderParameters, TreeInstance.PopulateGroupData,
// TreeInstance.RenderLod, TreeManager.BeginRenderingImpl):
//   - TEXCOORD0 holds final atlas tile UVs (m_renderUv0..3); no _TileRect / _ShadowMatrix required.
//   - TEXCOORD1 holds corner offsets (m_renderUv0B..3B).
//   - POSITION = (corner.x, m_center.y + corner.y, 0), so centerOffsetY = v.vertex.y - v.uv1.y.
//   - Camera passes use straight alpha (_XYCAMap.a when _HasXycaMap > 0.5, else _MainTex.a).
//   - Live CS1 m_renderXycaTexture.b stores straight colorMask (~1.0 foliage, ~0.0 bark; verified via
//     LOD ATLAS DIAG: meanB=0.21 vs meanA=0.23), unlike Near disk _XYCAMap.b which is inverted.
//   - ShadowCaster uses _ShadowAMap.a when _HasShadowAMap > 0.5, else _XYCAMap.a / _MainTex.a, and
//     offsets the billboard plane along -wNrm (-UNITY_MATRIX_V[2].xyz, backPush) to prevent flat-quad self-shadowing in DeferredLighting.
//   - View matrix row 2 (+UNITY_MATRIX_V[2].xyz) points toward the camera in Unity OpenGL view space.
// No vanilla or third-party shader source copied.
Shader "CS1Turbo/TreeLodInstancedIndirect"
{
    Properties
    {
        _MainTex ("Atlas Diffuse (RGB/A)", 2D) = "white" {}
        _XYCAMap ("Atlas XYCA (Normal XY / ColorMask / Alpha)", 2D) = "bump" {}
        _HasXycaMap ("Has XYCA Map", Float) = 0
        _ShadowAMap ("Atlas Shadow (A)", 2D) = "white" {}
        _HasShadowAMap ("Has ShadowA Map", Float) = 0
        _Cutoff ("Alpha Cutoff", Range(0.0, 1.0)) = 0.5
        _Shininess ("Shininess", Range(0.03, 1.0)) = 0.15
    }
    SubShader
    {
        Tags { "Queue"="AlphaTest" "RenderType"="TransparentCutout" "IgnoreProjector"="True" }
        LOD 100
        Cull Off

        Pass
        {
            Name "PREPASSBASE"
            Tags { "LightMode"="PrePassBase" }

            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 4.5
            #include "UnityCG.cginc"

            struct CS1TreeInstanceData
            {
                float4 posScale;    // xyz = world pos (incl. m_center.y*(scale-1)), w = uniform scale
                float4 colorWind;   // rgb = linear tint, a = wind speed
                float4 indexRuined; // xyz = objectIndex, w = disableRuined
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;
            float _Shininess;

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
                float2 uv1 : TEXCOORD1;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 camRight : TEXCOORD1;
                float3 camUp : TEXCOORD2;
                float3 camFront : TEXCOORD3;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 camRight = UNITY_MATRIX_V[0].xyz;
                float3 camUp = UNITY_MATRIX_V[1].xyz;
                float3 camFront = UNITY_MATRIX_V[2].xyz;
                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float centerOffsetY = lerp(0.0, v.vertex.y - v.uv1.y, hasCorner);
                float3 centerWorld = inst.posScale.xyz + float3(0.0, centerOffsetY, 0.0);
                float topMask = step(0.0, corner.y);
                float sway = sin(_Time.y * (1.2 + inst.colorWind.a * 1.8) + centerWorld.x * 0.17 + centerWorld.z * 0.13) * inst.colorWind.a * topMask * 0.22;
                float3 wPos = centerWorld + (camRight * (corner.x + sway) + camUp * corner.y) * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.camRight = camRight;
                o.camUp = camUp;
                o.camFront = camFront;
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? xyca.a : tex2D(_MainTex, i.uv).a;
                clip(alpha - _Cutoff);

                float2 nxy = xyca.rg * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 wn = normalize(i.camRight * nxy.x + i.camUp * nxy.y + i.camFront * nz);
                float sumRg = xyca.r + xyca.g;
                float useFlat = max(1.0 - step(0.5, _HasXycaMap), max(step(1.92, sumRg), 1.0 - step(0.04, sumRg)));
                wn = normalize(lerp(wn, i.camFront, useFlat));
                return fixed4(wn * 0.5 + 0.5, saturate(_Shininess));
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

            struct CS1TreeInstanceData
            {
                float4 posScale;
                float4 colorWind;
                float4 indexRuined;
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            sampler2D _LightBuffer;
            float _Cutoff;

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
                float2 uv1 : TEXCOORD1;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float4 lightUV : TEXCOORD1;
                float3 camRight : TEXCOORD2;
                float3 camUp : TEXCOORD3;
                float3 camFront : TEXCOORD4;
                UNITY_FOG_COORDS(5)
                fixed3 instCol : COLOR;
                float2 ruinedCornerNorm : TEXCOORD6;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 camRight = UNITY_MATRIX_V[0].xyz;
                float3 camUp = UNITY_MATRIX_V[1].xyz;
                float3 camFront = UNITY_MATRIX_V[2].xyz;
                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float centerOffsetY = lerp(0.0, v.vertex.y - v.uv1.y, hasCorner);
                float3 centerWorld = inst.posScale.xyz + float3(0.0, centerOffsetY, 0.0);
                float topMask = step(0.0, corner.y);
                float sway = sin(_Time.y * (1.2 + inst.colorWind.a * 1.8) + centerWorld.x * 0.17 + centerWorld.z * 0.13) * inst.colorWind.a * topMask * 0.22;
                float3 wPos = centerWorld + (camRight * (corner.x + sway) + camUp * corner.y) * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.lightUV = ComputeScreenPos(o.pos);
                o.camRight = camRight;
                o.camUp = camUp;
                o.camFront = camFront;
                o.instCol = inst.colorWind.rgb;
                float cornerNormY = corner.y / max(1.0, abs(centerOffsetY));
                o.ruinedCornerNorm = float2(inst.indexRuined.w, cornerNormY);
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? xyca.a : tex.a;
                clip(alpha - _Cutoff);

                float2 nxy = xyca.rg * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 wn = normalize(i.camRight * nxy.x + i.camUp * nxy.y + i.camFront * nz);
                float sumRg = xyca.r + xyca.g;
                float useFlat = max(1.0 - step(0.5, _HasXycaMap), max(step(1.92, sumRg), 1.0 - step(0.04, sumRg)));
                wn = normalize(lerp(wn, i.camFront, useFlat));

                float colorMask = (_HasXycaMap > 0.5) ? xyca.b : 1.0;
                float instLum = dot(i.instCol, float3(0.299, 0.587, 0.114));
                fixed3 tint = lerp(fixed3(instLum, instLum, instLum), i.instCol, colorMask);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(-0.5, 0.2, i.ruinedCornerNorm.y)), 1.0, saturate(i.ruinedCornerNorm.x));
                fixed3 albedo = tex.rgb * tint * rootAO;

                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif

                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                half3 col = albedo * (light.rgb + ambient) + light.a * 0.04;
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

            struct CS1TreeInstanceData
            {
                float4 posScale;
                float4 colorWind;
                float4 indexRuined;
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;
            float _Shininess;

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
                float2 uv1 : TEXCOORD1;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 camRight : TEXCOORD1;
                float3 camUp : TEXCOORD2;
                float3 camFront : TEXCOORD3;
                fixed3 instCol : COLOR;
                float2 ruinedCornerNorm : TEXCOORD4;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 camRight = UNITY_MATRIX_V[0].xyz;
                float3 camUp = UNITY_MATRIX_V[1].xyz;
                float3 camFront = UNITY_MATRIX_V[2].xyz;
                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float centerOffsetY = lerp(0.0, v.vertex.y - v.uv1.y, hasCorner);
                float3 centerWorld = inst.posScale.xyz + float3(0.0, centerOffsetY, 0.0);
                float topMask = step(0.0, corner.y);
                float sway = sin(_Time.y * (1.2 + inst.colorWind.a * 1.8) + centerWorld.x * 0.17 + centerWorld.z * 0.13) * inst.colorWind.a * topMask * 0.22;
                float3 wPos = centerWorld + (camRight * (corner.x + sway) + camUp * corner.y) * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.camRight = camRight;
                o.camUp = camUp;
                o.camFront = camFront;
                o.instCol = inst.colorWind.rgb;
                float cornerNormY = corner.y / max(1.0, abs(centerOffsetY));
                o.ruinedCornerNorm = float2(inst.indexRuined.w, cornerNormY);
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
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? xyca.a : tex.a;
                clip(alpha - _Cutoff);

                float2 nxy = xyca.rg * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 wn = normalize(i.camRight * nxy.x + i.camUp * nxy.y + i.camFront * nz);
                float sumRg = xyca.r + xyca.g;
                float useFlat = max(1.0 - step(0.5, _HasXycaMap), max(step(1.92, sumRg), 1.0 - step(0.04, sumRg)));
                wn = normalize(lerp(wn, i.camFront, useFlat));

                float colorMask = (_HasXycaMap > 0.5) ? xyca.b : 1.0;
                float instLum = dot(i.instCol, float3(0.299, 0.587, 0.114));
                fixed3 tint = lerp(fixed3(instLum, instLum, instLum), i.instCol, colorMask);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(-0.5, 0.2, i.ruinedCornerNorm.y)), 1.0, saturate(i.ruinedCornerNorm.x));
                half3 albedo = tex.rgb * tint * rootAO;

                outDiffuse = half4(albedo, 1.0);
                outSpecSmoothness = half4(0.03, 0.03, 0.03, saturate(_Shininess));
                outNormal = half4(wn * 0.5 + 0.5, 1.0);
                half3 emission = albedo * max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                #ifndef UNITY_HDR_ON
                    emission = exp2(-emission);
                #endif
                outEmission = half4(emission, 1.0);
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

            struct CS1TreeInstanceData
            {
                float4 posScale;
                float4 colorWind;
                float4 indexRuined;
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
                float2 uv1 : TEXCOORD1;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 camRight : TEXCOORD1;
                float3 camUp : TEXCOORD2;
                float3 camFront : TEXCOORD3;
                UNITY_FOG_COORDS(4)
                fixed3 instCol : COLOR;
                float2 ruinedCornerNorm : TEXCOORD5;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 camRight = UNITY_MATRIX_V[0].xyz;
                float3 camUp = UNITY_MATRIX_V[1].xyz;
                float3 camFront = UNITY_MATRIX_V[2].xyz;
                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float centerOffsetY = lerp(0.0, v.vertex.y - v.uv1.y, hasCorner);
                float3 centerWorld = inst.posScale.xyz + float3(0.0, centerOffsetY, 0.0);
                float topMask = step(0.0, corner.y);
                float sway = sin(_Time.y * (1.2 + inst.colorWind.a * 1.8) + centerWorld.x * 0.17 + centerWorld.z * 0.13) * inst.colorWind.a * topMask * 0.22;
                float3 wPos = centerWorld + (camRight * (corner.x + sway) + camUp * corner.y) * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.camRight = camRight;
                o.camUp = camUp;
                o.camFront = camFront;
                o.instCol = inst.colorWind.rgb;
                float cornerNormY = corner.y / max(1.0, abs(centerOffsetY));
                o.ruinedCornerNorm = float2(inst.indexRuined.w, cornerNormY);
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? xyca.a : tex.a;
                clip(alpha - _Cutoff);

                float2 nxy = xyca.rg * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 wn = normalize(i.camRight * nxy.x + i.camUp * nxy.y + i.camFront * nz);
                float sumRg = xyca.r + xyca.g;
                float useFlat = max(1.0 - step(0.5, _HasXycaMap), max(step(1.92, sumRg), 1.0 - step(0.04, sumRg)));
                wn = normalize(lerp(wn, i.camFront, useFlat));

                float colorMask = (_HasXycaMap > 0.5) ? xyca.b : 1.0;
                float instLum = dot(i.instCol, float3(0.299, 0.587, 0.114));
                fixed3 tint = lerp(fixed3(instLum, instLum, instLum), i.instCol, colorMask);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(-0.5, 0.2, i.ruinedCornerNorm.y)), 1.0, saturate(i.ruinedCornerNorm.x));
                fixed3 albedo = tex.rgb * tint * rootAO;

                float3 lDir = normalize(_WorldSpaceLightPos0.xyz);
                float ndl = saturate(dot(wn, lDir));
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                half3 col = albedo * (_LightColor0.rgb * ndl + ambient);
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

            struct CS1TreeInstanceData
            {
                float4 posScale;
                float4 colorWind;
                float4 indexRuined;
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            sampler2D _ShadowAMap;
            float _HasShadowAMap;
            float _Cutoff;

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
                float2 uv1 : TEXCOORD1;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                V2F_SHADOW_CASTER;
                float2 uv : TEXCOORD1;
            };

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];

                float3 right = UNITY_MATRIX_V[0].xyz;
                float3 up = UNITY_MATRIX_V[1].xyz;
                float3 wNrm = normalize(UNITY_MATRIX_V[2].xyz);

                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float centerOffsetY = lerp(0.0, v.vertex.y - v.uv1.y, hasCorner);
                float3 centerWorld = inst.posScale.xyz + float3(0.0, centerOffsetY, 0.0);
                float topMask = step(0.0, corner.y);
                float sway = sin(_Time.y * (1.2 + inst.colorWind.a * 1.8) + centerWorld.x * 0.17 + centerWorld.z * 0.13) * inst.colorWind.a * topMask * 0.22;
                float3 wPos = centerWorld + (right * (corner.x + sway) + up * corner.y) * inst.posScale.w;
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);

                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
                    float backPush = max(abs(corner.x), abs(corner.y) * 0.65) * inst.posScale.w;
                    float4 wp = float4(wPos - wNrm * backPush, 1.0);
                    if (unity_LightShadowBias.z != 0.0)
                    {
                        float3 lDir = normalize(UnityWorldSpaceLightDir(wp.xyz));
                        float shadowCos = dot(wNrm, lDir);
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
                fixed sAlpha = (_HasShadowAMap > 0.5)
                    ? tex2D(_ShadowAMap, i.uv).a
                    : ((_HasXycaMap > 0.5) ? tex2D(_XYCAMap, i.uv).a : tex2D(_MainTex, i.uv).a);
                clip(sAlpha - _Cutoff);
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
