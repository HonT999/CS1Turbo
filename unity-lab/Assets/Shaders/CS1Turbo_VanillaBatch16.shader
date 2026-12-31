Shader "CS1TurboLab/VanillaBatch16"
{
    Properties
    {
        _MainTex ("Albedo (RGB)", 2D) = "white" {}
        _Shininess ("Shininess", Range(0.03, 1.0)) = 0.25
    }
    SubShader
    {
        Tags { "RenderType"="Opaque" }
        LOD 200

        Pass
        {
            Name "PREPASSBASE"
            Tags { "LightMode"="PrePassBase" }

            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 3.5
            #include "UnityCG.cginc"

            float _Shininess;
            float4 _BatchLocations[16]; // xyz = world pos, w = yaw (rad)
            float4 _BatchScales[16];    // x = uniform scale
            float4 _BatchColors[16];    // rgb = linear tint

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                fixed4 color : COLOR;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float3 worldNormal : TEXCOORD0;
            };

            void TransformCopy(float4 vtx, float3 nrm, fixed alphaIdx, out float3 wPos, out float3 wNrm)
            {
                int idx = (int)round(alphaIdx * 15.0);
                idx = clamp(idx, 0, 15);
                float4 loc = _BatchLocations[idx];
                float scl = _BatchScales[idx].x;
                float s = sin(loc.w);
                float c = cos(loc.w);
                float3 scaled = vtx.xyz * scl;
                wPos.x = loc.x + scaled.x * c + scaled.z * s;
                wPos.y = loc.y + scaled.y;
                wPos.z = loc.z - scaled.x * s + scaled.z * c;
                wNrm.x = nrm.x * c + nrm.z * s;
                wNrm.y = nrm.y;
                wNrm.z = -nrm.x * s + nrm.z * c;
            }

            v2f vert(appdata v)
            {
                v2f o;
                float3 wPos, wNrm;
                TransformCopy(v.vertex, v.normal, v.color.a, wPos, wNrm);
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.worldNormal = normalize(wNrm);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                float3 n = normalize(i.worldNormal) * 0.5 + 0.5;
                return fixed4(n, _Shininess);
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
            #pragma target 3.5
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _LightBuffer;
            float4 _BatchLocations[16];
            float4 _BatchScales[16];
            float4 _BatchColors[16];

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
                fixed4 color : COLOR;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float4 lightUV : TEXCOORD1;
                fixed4 instCol : COLOR;
            };

            v2f vert(appdata v)
            {
                v2f o;
                int idx = (int)round(v.color.a * 15.0);
                idx = clamp(idx, 0, 15);
                float4 loc = _BatchLocations[idx];
                float scl = _BatchScales[idx].x;
                float s = sin(loc.w);
                float c = cos(loc.w);
                float3 scaled = v.vertex.xyz * scl;
                float3 wPos;
                wPos.x = loc.x + scaled.x * c + scaled.z * s;
                wPos.y = loc.y + scaled.y;
                wPos.z = loc.z - scaled.x * s + scaled.z * c;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.lightUV = ComputeScreenPos(o.pos);
                o.instCol = _BatchColors[idx];
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 albedo = tex2D(_MainTex, i.uv) * i.instCol;
                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif
                fixed3 lit = albedo.rgb * (light.rgb + unity_AmbientSky.rgb * 0.35) + light.a * 0.12;
                return fixed4(saturate(lit), 1.0);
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
            #pragma target 3.5
            #pragma multi_compile_fwdbase
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "AutoLight.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            float4 _BatchLocations[16];
            float4 _BatchScales[16];
            float4 _BatchColors[16];

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                fixed4 color : COLOR;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                fixed4 instCol : COLOR;
                SHADOW_COORDS(2)
            };

            v2f vert(appdata v)
            {
                v2f o;
                int idx = (int)round(v.color.a * 15.0);
                idx = clamp(idx, 0, 15);
                float4 loc = _BatchLocations[idx];
                float scl = _BatchScales[idx].x;
                float s = sin(loc.w);
                float c = cos(loc.w);
                float3 scaled = v.vertex.xyz * scl;
                float3 wPos;
                wPos.x = loc.x + scaled.x * c + scaled.z * s;
                wPos.y = loc.y + scaled.y;
                wPos.z = loc.z - scaled.x * s + scaled.z * c;
                float3 wNrm;
                wNrm.x = v.normal.x * c + v.normal.z * s;
                wNrm.y = v.normal.y;
                wNrm.z = -v.normal.x * s + v.normal.z * c;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = normalize(wNrm);
                o.instCol = _BatchColors[idx];
                #if defined(SHADOWS_SCREEN)
                    #if defined(UNITY_NO_SCREENSPACE_SHADOWS)
                        o._ShadowCoord = mul(unity_WorldToShadow[0], float4(wPos, 1.0));
                    #else
                        o._ShadowCoord = ComputeScreenPos(o.pos);
                    #endif
                #endif
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 albedo = tex2D(_MainTex, i.uv) * i.instCol;
                float3 n = normalize(i.worldNormal);
                float ndl = max(0.0, dot(n, normalize(_WorldSpaceLightPos0.xyz)));
                fixed shadow = SHADOW_ATTENUATION(i);
                fixed3 col = albedo.rgb * (unity_AmbientSky.rgb * 0.45 + _LightColor0.rgb * ndl * shadow);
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
            #pragma target 3.5
            #pragma multi_compile_shadowcaster
            #include "UnityCG.cginc"

            float4 _BatchLocations[16];
            float4 _BatchScales[16];

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                fixed4 color : COLOR;
            };

            struct v2f
            {
                V2F_SHADOW_CASTER;
            };

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                int idx = (int)round(v.color.a * 15.0);
                idx = clamp(idx, 0, 15);
                float4 loc = _BatchLocations[idx];
                float scl = _BatchScales[idx].x;
                float s = sin(loc.w);
                float c = cos(loc.w);
                float3 scaled = v.vertex.xyz * scl;
                float3 wPos;
                wPos.x = loc.x + scaled.x * c + scaled.z * s;
                wPos.y = loc.y + scaled.y;
                wPos.z = loc.z - scaled.x * s + scaled.z * c;
                float3 wNrm;
                wNrm.x = v.normal.x * c + v.normal.z * s;
                wNrm.y = v.normal.y;
                wNrm.z = -v.normal.x * s + v.normal.z * c;
                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
                    float4 clipPos = UnityClipSpaceShadowCasterPos(float4(wPos, 1.0), normalize(wNrm));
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
