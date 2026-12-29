// Clean-room Unity 5.6.7f1 DX11 instanced tree shader (Near mesh, DrawMeshInstancedIndirect).
// Upgraded Wave 4: _XYSMap normal/spec sampling, disableRuined hook, ShadeSH9 day/night ambient.
// No vanilla or third-party shader source copied.
Shader "CS1Turbo/TreeNearInstancedIndirect"
{
    Properties
    {
        _MainTex ("Albedo (RGBA)", 2D) = "white" {}
        _XYSMap ("XYS Map (Normal/Spec)", 2D) = "bump" {}
        _Cutoff ("Alpha Cutoff", Range(0.0, 1.0)) = 0.5
        _Shininess ("Shininess", Range(0.03, 1.0)) = 0.20
    }
    SubShader
    {
        Tags { "Queue"="AlphaTest" "RenderType"="TransparentCutout" "IgnoreProjector"="True" }
        LOD 200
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
                float4 posScale;    // xyz = world pos, w = uniform scale
                float4 colorWind;   // rgb = color tint, a = wind speed
                float4 indexRuined; // xyz = objectIndex, w = disableRuined
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYSMap;
            float _Cutoff;
            float _Shininess;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
            };

            float3 ApplyTreeWind(float3 localPos, float windSpeed, float3 worldOrigin)
            {
                float h = saturate(localPos.y * 0.12);
                float phase = _Time.y * (1.2 + windSpeed * 1.8) + worldOrigin.x * 0.17 + worldOrigin.z * 0.13;
                float sway = sin(phase) * windSpeed * h * h * 0.18;
                return float3(localPos.x + sway, localPos.y, localPos.z + sway * 0.45);
            }

            float3 ApplyXysNormal(float3 geoN, float3 xys)
            {
                float2 nxy = xys.xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 up = abs(geoN.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                float3 tangent = normalize(cross(up, geoN));
                float3 bitangent = cross(geoN, tangent);
                // Safe blend: neutral (0.5, 0.5) maps close to geoN; unbound white yields subtle perturbation
                float3 perturbed = tangent * nxy.x + bitangent * nxy.y + geoN * nz;
                float isWhite = step(1.92, xys.r + xys.g);
                return normalize(lerp(perturbed, geoN, isWhite));
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 swayed = ApplyTreeWind(v.vertex.xyz, inst.colorWind.a, inst.posScale.xyz);
                float3 wPos = inst.posScale.xyz + swayed * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = normalize(v.normal);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed alpha = tex2D(_MainTex, i.uv).a;
                clip(alpha - _Cutoff);
                fixed3 xys = tex2D(_XYSMap, i.uv).rgb;
                float3 wn = ApplyXysNormal(normalize(i.worldNormal), xys);
                float specPower = saturate(lerp(_Shininess, xys.b, 0.5));
                return fixed4(wn * 0.5 + 0.5, specPower);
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
            sampler2D _XYSMap;
            sampler2D _LightBuffer;
            float _Cutoff;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                float4 lightUV : TEXCOORD2;
                UNITY_FOG_COORDS(3)
                fixed3 instCol : COLOR;
                float2 ruinedHeight : TEXCOORD4;
            };

            float3 ApplyTreeWind(float3 localPos, float windSpeed, float3 worldOrigin)
            {
                float h = saturate(localPos.y * 0.12);
                float phase = _Time.y * (1.2 + windSpeed * 1.8) + worldOrigin.x * 0.17 + worldOrigin.z * 0.13;
                float sway = sin(phase) * windSpeed * h * h * 0.18;
                return float3(localPos.x + sway, localPos.y, localPos.z + sway * 0.45);
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 swayed = ApplyTreeWind(v.vertex.xyz, inst.colorWind.a, inst.posScale.xyz);
                float3 wPos = inst.posScale.xyz + swayed * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = normalize(v.normal);
                o.lightUV = ComputeScreenPos(o.pos);
                o.instCol = inst.colorWind.rgb;
                o.ruinedHeight = float2(inst.indexRuined.w, max(0.0, v.vertex.y));
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                clip(tex.a - _Cutoff);
                fixed3 xys = tex2D(_XYSMap, i.uv).rgb;

                // Subtle ground-contact shading when disableRuined == 0
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.ruinedHeight.y)), 1.0, saturate(i.ruinedHeight.x));
                fixed3 albedo = tex.rgb * i.instCol * rootAO;

                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif

                float3 wn = normalize(i.worldNormal);
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                half specScale = lerp(0.04, 0.14, xys.b);
                fixed3 col = albedo * (light.rgb + ambient) + light.a * specScale;
                UNITY_APPLY_FOG(i.fogCoord, col);
                return fixed4(saturate(col), 1.0);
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

            struct CS1TreeInstanceData
            {
                float4 posScale;
                float4 colorWind;
                float4 indexRuined;
            };

            StructuredBuffer<CS1TreeInstanceData> _CS1TreeInstances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYSMap;
            float _Cutoff;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                fixed3 instCol : COLOR;
                SHADOW_COORDS(2)
                UNITY_FOG_COORDS(3)
                float2 ruinedHeight : TEXCOORD4;
            };

            float3 ApplyTreeWind(float3 localPos, float windSpeed, float3 worldOrigin)
            {
                float h = saturate(localPos.y * 0.12);
                float phase = _Time.y * (1.2 + windSpeed * 1.8) + worldOrigin.x * 0.17 + worldOrigin.z * 0.13;
                float sway = sin(phase) * windSpeed * h * h * 0.18;
                return float3(localPos.x + sway, localPos.y, localPos.z + sway * 0.45);
            }

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 swayed = ApplyTreeWind(v.vertex.xyz, inst.colorWind.a, inst.posScale.xyz);
                float3 wPos = inst.posScale.xyz + swayed * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = normalize(v.normal);
                o.instCol = inst.colorWind.rgb;
                o.ruinedHeight = float2(inst.indexRuined.w, max(0.0, v.vertex.y));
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
                clip(tex.a - _Cutoff);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.ruinedHeight.y)), 1.0, saturate(i.ruinedHeight.x));
                fixed3 albedo = tex.rgb * i.instCol * rootAO;
                float3 wn = normalize(i.worldNormal);
                float ndl = max(0.0, dot(wn, normalize(_WorldSpaceLightPos0.xyz)));
                fixed shadow = SHADOW_ATTENUATION(i);
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                fixed3 col = albedo * (ambient + _LightColor0.rgb * ndl * shadow);
                UNITY_APPLY_FOG(i.fogCoord, col);
                return fixed4(saturate(col), 1.0);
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
            float _Cutoff;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                V2F_SHADOW_CASTER;
                float2 uv : TEXCOORD1;
            };

            float3 ApplyTreeWind(float3 localPos, float windSpeed, float3 worldOrigin)
            {
                float h = saturate(localPos.y * 0.12);
                float phase = _Time.y * (1.2 + windSpeed * 1.8) + worldOrigin.x * 0.17 + worldOrigin.z * 0.13;
                float sway = sin(phase) * windSpeed * h * h * 0.18;
                return float3(localPos.x + sway, localPos.y, localPos.z + sway * 0.45);
            }

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 swayed = ApplyTreeWind(v.vertex.xyz, inst.colorWind.a, inst.posScale.xyz);
                float3 wPos = inst.posScale.xyz + swayed * inst.posScale.w;
                float3 wNrm = normalize(v.normal);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);

                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
                    // Explicit world-space normal-offset bias + UNITY_MATRIX_VP to avoid Unity 5.6
                    // DrawMeshInstancedIndirect stale unity_ObjectToWorld in UnityClipSpaceShadowCasterPos().
                    float4 wp = float4(wPos, 1.0);
                    if (unity_LightShadowBias.z != 0.0)
                    {
                        float3 wl = normalize(UnityWorldSpaceLightDir(wp.xyz));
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
                fixed alpha = tex2D(_MainTex, i.uv).a;
                clip(alpha - _Cutoff);
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
