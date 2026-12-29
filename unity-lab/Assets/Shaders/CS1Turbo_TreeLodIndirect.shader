// Clean-room Unity 5.6.7f1 DX11 instanced tree LOD shader (m_lodMesh1 billboard, DrawMeshInstancedIndirect).
// Upgraded Wave 4: camera-facing TEXCOORD1 billboard expansion, _XYCAMap/_ShadowAMap/_TileRect/_ShadowMatrix
// sampling, disableRuined hook, and ShadeSH9 day/night ambient.
// NOTE: CS1's m_lodMesh1 is a 4-vert camera-facing impostor quad where NORMAL stores objectIndex (not a normal),
// TEXCOORD0 holds atlas tile UVs (m_renderUv0..3), and TEXCOORD1 holds corner offsets (m_renderUv0B..3B).
Shader "CS1Turbo/TreeLodInstancedIndirect"
{
    Properties
    {
        _MainTex ("Atlas Diffuse (RGBA)", 2D) = "white" {}
        _XYCAMap ("Atlas XYCA (Normal XY / AO / Alpha)", 2D) = "bump" {}
        _ShadowAMap ("Atlas Shadow", 2D) = "white" {}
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
            float4 _TileRect;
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
                float3 camBack : TEXCOORD3;
            };

            float2 ResolveAtlasUv(float2 rawUv)
            {
                float2 uv = TRANSFORM_TEX(rawUv, _MainTex);
                float useRect = step(1e-4, _TileRect.z * _TileRect.w);
                return lerp(uv, _TileRect.xy + rawUv * _TileRect.zw, useRect);
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 camRight = UNITY_MATRIX_V[0].xyz;
                float3 camUp = UNITY_MATRIX_V[1].xyz;
                float3 camBack = -UNITY_MATRIX_V[2].xyz;
                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float3 wPos = inst.posScale.xyz + (camRight * corner.x + camUp * corner.y) * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = ResolveAtlasUv(v.uv);
                o.camRight = camRight;
                o.camUp = camUp;
                o.camBack = camBack;
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed alphaMain = tex2D(_MainTex, i.uv).a;
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = min(alphaMain, lerp(1.0, xyca.a, step(0.01, xyca.a)));
                clip(alpha - _Cutoff);

                // Reconstruct billboard normal in world space from _XYCAMap.rg (view-space normal XY)
                float2 nxy = xyca.rg * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 wn = normalize(i.camRight * nxy.x + i.camUp * nxy.y + i.camBack * nz);
                float isWhite = step(1.92, xyca.r + xyca.g);
                wn = normalize(lerp(wn, i.camBack, isWhite));
                return fixed4(wn * 0.5 + 0.5, _Shininess);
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
            sampler2D _ShadowAMap;
            sampler2D _LightBuffer;
            float4x4 _ShadowMatrix;
            float4 _TileRect;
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
                float2 shadowUv : TEXCOORD1;
                float4 lightUV : TEXCOORD2;
                float3 worldNormal : TEXCOORD3;
                UNITY_FOG_COORDS(4)
                fixed3 instCol : COLOR;
                float2 ruinedCornerY : TEXCOORD5;
            };

            float2 ResolveAtlasUv(float2 rawUv)
            {
                float2 uv = TRANSFORM_TEX(rawUv, _MainTex);
                float useRect = step(1e-4, _TileRect.z * _TileRect.w);
                return lerp(uv, _TileRect.xy + rawUv * _TileRect.zw, useRect);
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 camRight = UNITY_MATRIX_V[0].xyz;
                float3 camUp = UNITY_MATRIX_V[1].xyz;
                float3 camBack = -UNITY_MATRIX_V[2].xyz;
                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float3 wPos = inst.posScale.xyz + (camRight * corner.x + camUp * corner.y) * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = ResolveAtlasUv(v.uv);

                // Project through _ShadowMatrix when valid; otherwise sample _ShadowAMap at atlas UV
                float smValid = step(1e-4, abs(_ShadowMatrix._m00) + abs(_ShadowMatrix._m11) + abs(_ShadowMatrix._m22));
                float2 projUv = mul(_ShadowMatrix, float4(wPos, 1.0)).xy;
                o.shadowUv = lerp(o.uv, projUv, smValid);

                o.lightUV = ComputeScreenPos(o.pos);
                o.worldNormal = normalize(camBack);
                o.instCol = inst.colorWind.rgb;
                o.ruinedCornerY = float2(inst.indexRuined.w, max(0.0, corner.y));
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = min(tex.a, lerp(1.0, xyca.a, step(0.01, xyca.a)));
                clip(alpha - _Cutoff);

                // _XYCAMap.b carries AO/color cavity mask; _ShadowAMap.r carries atlas shadow factor
                half aoMask = lerp(0.75, 1.0, xyca.b);
                half atlasShadow = lerp(0.65, 1.0, tex2D(_ShadowAMap, i.shadowUv).r);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.ruinedCornerY.y)), 1.0, saturate(i.ruinedCornerY.x));
                fixed3 albedo = tex.rgb * i.instCol * aoMask * rootAO;

                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif

                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(normalize(i.worldNormal), 1.0)));
                half3 col = albedo * (light.rgb * atlasShadow + ambient) + light.a * 0.04;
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
            float4 _TileRect;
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

            float2 ResolveAtlasUv(float2 rawUv)
            {
                float2 uv = TRANSFORM_TEX(rawUv, _MainTex);
                float useRect = step(1e-4, _TileRect.z * _TileRect.w);
                return lerp(uv, _TileRect.xy + rawUv * _TileRect.zw, useRect);
            }

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];

                // Face the shadow light so billboard casts full silhouette from any sun angle
                float3 lDir = normalize(UnityWorldSpaceLightDir(inst.posScale.xyz));
                float3 upRef = abs(lDir.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                float3 right = normalize(cross(upRef, lDir));
                float3 up = cross(lDir, right);

                float hasCorner = step(1e-5, abs(v.uv1.x) + abs(v.uv1.y));
                float2 corner = lerp(v.vertex.xy, v.uv1, hasCorner);
                float3 wPos = inst.posScale.xyz + (right * corner.x + up * corner.y) * inst.posScale.w;
                float3 wNrm = lDir;
                o.uv = ResolveAtlasUv(v.uv);

                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
                    float4 wp = float4(wPos, 1.0);
                    if (unity_LightShadowBias.z != 0.0)
                    {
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
                fixed alphaMain = tex2D(_MainTex, i.uv).a;
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = min(alphaMain, lerp(1.0, xyca.a, step(0.01, xyca.a)));
                clip(alpha - _Cutoff);
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
