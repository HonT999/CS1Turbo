// Clean-room Unity 5.6.7f1 DX11 instanced tree shader (Near mesh, DrawMeshInstanced SM 3.5 fallback).
// Fixed for CS1 _XYCAMap layout (RG=normal XY, B=inverted color mask, A=inverted cutout alpha)
// plus Deferred G-Buffer pass and ShadeSH9 day/night ambient.
// Uses Unity 5.6 1-argument UNITY_ACCESS_INSTANCED_PROP.
Shader "CS1Turbo/TreeNearInstancedDMI"
{
    Properties
    {
        _MainTex ("Albedo (RGB)", 2D) = "white" {}
        _XYCAMap ("XYCA Map (NormalXY/InvColorMask/InvAlpha)", 2D) = "black" {}
        _HasXycaMap ("Has XYCA Map", Float) = 0
        _Color ("Color (rgb=tint, a=wind)", Color) = (1,1,1,0)
        _ObjectIndex ("Object Index", Vector) = (0,0,0,0)
        _DisableRuined ("Disable Ruined", Float) = 0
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
            #pragma target 3.5
            #pragma multi_compile_instancing
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;
            float _Shininess;

            UNITY_INSTANCING_CBUFFER_START(TreeProps)
                UNITY_DEFINE_INSTANCED_PROP(fixed4, _Color)
                UNITY_DEFINE_INSTANCED_PROP(float4, _ObjectIndex)
                UNITY_DEFINE_INSTANCED_PROP(float, _DisableRuined)
            UNITY_INSTANCING_CBUFFER_END

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            float3 ApplyXycaNormal(float3 geoN, float2 xy, float hasXyca)
            {
                if (hasXyca <= 0.5) return geoN;
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 up = abs(geoN.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                float3 tangent = normalize(cross(up, geoN));
                float3 bitangent = cross(geoN, tangent);
                float3 perturbed = tangent * nxy.x + bitangent * nxy.y + geoN * nz;
                float isWhite = step(1.92, xy.x + xy.y);
                return normalize(lerp(perturbed, geoN, isWhite));
            }

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_TRANSFER_INSTANCE_ID(v, o);
                fixed4 c = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float h = saturate(v.vertex.y * 0.12);
                float3 origin = unity_ObjectToWorld._m03_m13_m23;
                float phase = _Time.y * (1.2 + c.a * 1.8) + origin.x * 0.17 + origin.z * 0.13;
                float sway = sin(phase) * c.a * h * h * 0.18;
                float4 p = float4(v.vertex.x + sway, v.vertex.y, v.vertex.z + sway * 0.45, 1.0);
                o.pos = UnityObjectToClipPos(p);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = UnityObjectToWorldNormal(v.normal);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                UNITY_SETUP_INSTANCE_ID(i);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? (1.0 - xyca.a) : tex2D(_MainTex, i.uv).a;
                clip(alpha - _Cutoff);
                float3 wn = ApplyXycaNormal(normalize(i.worldNormal), xyca.rg, _HasXycaMap);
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
            #pragma target 3.5
            #pragma multi_compile_instancing
            #pragma multi_compile_prepassfinal
            #pragma multi_compile_fog
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            sampler2D _LightBuffer;
            float _Cutoff;

            UNITY_INSTANCING_CBUFFER_START(TreeProps)
                UNITY_DEFINE_INSTANCED_PROP(fixed4, _Color)
                UNITY_DEFINE_INSTANCED_PROP(float4, _ObjectIndex)
                UNITY_DEFINE_INSTANCED_PROP(float, _DisableRuined)
            UNITY_INSTANCING_CBUFFER_END

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                float4 lightUV : TEXCOORD2;
                float localY : TEXCOORD3;
                UNITY_FOG_COORDS(4)
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_TRANSFER_INSTANCE_ID(v, o);
                fixed4 c = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float h = saturate(v.vertex.y * 0.12);
                float3 origin = unity_ObjectToWorld._m03_m13_m23;
                float phase = _Time.y * (1.2 + c.a * 1.8) + origin.x * 0.17 + origin.z * 0.13;
                float sway = sin(phase) * c.a * h * h * 0.18;
                float4 p = float4(v.vertex.x + sway, v.vertex.y, v.vertex.z + sway * 0.45, 1.0);
                o.pos = UnityObjectToClipPos(p);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = UnityObjectToWorldNormal(v.normal);
                o.lightUV = ComputeScreenPos(o.pos);
                o.localY = max(0.0, v.vertex.y);
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                UNITY_SETUP_INSTANCE_ID(i);
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? (1.0 - xyca.a) : tex.a;
                clip(alpha - _Cutoff);

                fixed4 instCol = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float disableRuined = UNITY_ACCESS_INSTANCED_PROP(_DisableRuined);
                float colorMask = (_HasXycaMap > 0.5) ? (1.0 - xyca.b) : 1.0;
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.localY)), 1.0, saturate(disableRuined));
                float instLum = dot(instCol.rgb, float3(0.299, 0.587, 0.114));
                fixed3 tint = lerp(fixed3(instLum, instLum, instLum), instCol.rgb, colorMask);
                fixed3 albedo = tex.rgb * tint * rootAO;
                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif
                float3 wn = normalize(i.worldNormal);
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));
                half3 col = albedo * (light.rgb + ambient) + light.a * 0.05;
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
            #pragma target 3.5
            #pragma multi_compile_instancing
            #pragma multi_compile ___ UNITY_HDR_ON
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;
            float _Shininess;

            UNITY_INSTANCING_CBUFFER_START(TreeProps)
                UNITY_DEFINE_INSTANCED_PROP(fixed4, _Color)
                UNITY_DEFINE_INSTANCED_PROP(float4, _ObjectIndex)
                UNITY_DEFINE_INSTANCED_PROP(float, _DisableRuined)
            UNITY_INSTANCING_CBUFFER_END

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                float localY : TEXCOORD2;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            float3 ApplyXycaNormal(float3 geoN, float2 xy, float hasXyca)
            {
                if (hasXyca <= 0.5) return geoN;
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 up = abs(geoN.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                float3 tangent = normalize(cross(up, geoN));
                float3 bitangent = cross(geoN, tangent);
                float3 perturbed = tangent * nxy.x + bitangent * nxy.y + geoN * nz;
                float isWhite = step(1.92, xy.x + xy.y);
                return normalize(lerp(perturbed, geoN, isWhite));
            }

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_TRANSFER_INSTANCE_ID(v, o);
                fixed4 c = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float h = saturate(v.vertex.y * 0.12);
                float3 origin = unity_ObjectToWorld._m03_m13_m23;
                float phase = _Time.y * (1.2 + c.a * 1.8) + origin.x * 0.17 + origin.z * 0.13;
                float sway = sin(phase) * c.a * h * h * 0.18;
                float4 p = float4(v.vertex.x + sway, v.vertex.y, v.vertex.z + sway * 0.45, 1.0);
                o.pos = UnityObjectToClipPos(p);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = UnityObjectToWorldNormal(v.normal);
                o.localY = max(0.0, v.vertex.y);
                return o;
            }

            void frag(
                v2f i,
                out half4 outDiffuse : SV_Target0,
                out half4 outSpecSmoothness : SV_Target1,
                out half4 outNormal : SV_Target2,
                out half4 outEmission : SV_Target3)
            {
                UNITY_SETUP_INSTANCE_ID(i);
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? (1.0 - xyca.a) : tex.a;
                clip(alpha - _Cutoff);

                fixed4 instCol = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float disableRuined = UNITY_ACCESS_INSTANCED_PROP(_DisableRuined);
                float colorMask = (_HasXycaMap > 0.5) ? (1.0 - xyca.b) : 1.0;
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.localY)), 1.0, saturate(disableRuined));
                float instLum = dot(instCol.rgb, float3(0.299, 0.587, 0.114));
                fixed3 tint = lerp(fixed3(instLum, instLum, instLum), instCol.rgb, colorMask);
                half3 albedo = tex.rgb * tint * rootAO;
                float3 wn = ApplyXycaNormal(normalize(i.worldNormal), xyca.rg, _HasXycaMap);
                half3 ambient = max(half3(0.0, 0.0, 0.0), ShadeSH9(half4(wn, 1.0)));

                outDiffuse = half4(albedo, 1.0);
                outSpecSmoothness = half4(0.04, 0.04, 0.04, saturate(_Shininess));
                outNormal = half4(wn * 0.5 + 0.5, 1.0);
                half3 em = albedo * ambient;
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
            #pragma target 3.5
            #pragma multi_compile_fwdbase
            #pragma multi_compile_instancing
            #pragma multi_compile_fog
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "AutoLight.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;

            UNITY_INSTANCING_CBUFFER_START(TreeProps)
                UNITY_DEFINE_INSTANCED_PROP(fixed4, _Color)
                UNITY_DEFINE_INSTANCED_PROP(float4, _ObjectIndex)
                UNITY_DEFINE_INSTANCED_PROP(float, _DisableRuined)
            UNITY_INSTANCING_CBUFFER_END

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldNormal : TEXCOORD1;
                float localY : TEXCOORD2;
                SHADOW_COORDS(3)
                UNITY_FOG_COORDS(4)
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            float3 ApplyXycaNormal(float3 geoN, float2 xy, float hasXyca)
            {
                if (hasXyca <= 0.5) return geoN;
                float2 nxy = xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 up = abs(geoN.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                float3 tangent = normalize(cross(up, geoN));
                float3 bitangent = cross(geoN, tangent);
                float3 perturbed = tangent * nxy.x + bitangent * nxy.y + geoN * nz;
                float isWhite = step(1.92, xy.x + xy.y);
                return normalize(lerp(perturbed, geoN, isWhite));
            }

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_TRANSFER_INSTANCE_ID(v, o);
                fixed4 c = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float h = saturate(v.vertex.y * 0.12);
                float3 origin = unity_ObjectToWorld._m03_m13_m23;
                float phase = _Time.y * (1.2 + c.a * 1.8) + origin.x * 0.17 + origin.z * 0.13;
                float sway = sin(phase) * c.a * h * h * 0.18;
                float4 p = float4(v.vertex.x + sway, v.vertex.y, v.vertex.z + sway * 0.45, 1.0);
                o.pos = UnityObjectToClipPos(p);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = UnityObjectToWorldNormal(v.normal);
                o.localY = max(0.0, v.vertex.y);
                TRANSFER_SHADOW(o);
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                UNITY_SETUP_INSTANCE_ID(i);
                fixed4 tex = tex2D(_MainTex, i.uv);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? (1.0 - xyca.a) : tex.a;
                clip(alpha - _Cutoff);

                fixed4 instCol = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float disableRuined = UNITY_ACCESS_INSTANCED_PROP(_DisableRuined);
                float colorMask = (_HasXycaMap > 0.5) ? (1.0 - xyca.b) : 1.0;
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.localY)), 1.0, saturate(disableRuined));
                float instLum = dot(instCol.rgb, float3(0.299, 0.587, 0.114));
                fixed3 tint = lerp(fixed3(instLum, instLum, instLum), instCol.rgb, colorMask);
                fixed3 albedo = tex.rgb * tint * rootAO;
                float3 wn = ApplyXycaNormal(normalize(i.worldNormal), xyca.rg, _HasXycaMap);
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
            #pragma target 3.5
            #pragma multi_compile_shadowcaster
            #pragma multi_compile_instancing
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYCAMap;
            float _HasXycaMap;
            float _Cutoff;

            UNITY_INSTANCING_CBUFFER_START(TreeProps)
                UNITY_DEFINE_INSTANCED_PROP(fixed4, _Color)
            UNITY_INSTANCING_CBUFFER_END

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            struct v2f
            {
                V2F_SHADOW_CASTER;
                float2 uv : TEXCOORD1;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_TRANSFER_INSTANCE_ID(v, o);
                fixed4 c = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float h = saturate(v.vertex.y * 0.12);
                float3 origin = unity_ObjectToWorld._m03_m13_m23;
                float phase = _Time.y * (1.2 + c.a * 1.8) + origin.x * 0.17 + origin.z * 0.13;
                float sway = sin(phase) * c.a * h * h * 0.18;
                v.vertex.x += sway;
                v.vertex.z += sway * 0.45;
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                TRANSFER_SHADOW_CASTER_NORMALOFFSET(o)
                return o;
            }

            float4 frag(v2f i) : SV_Target
            {
                UNITY_SETUP_INSTANCE_ID(i);
                fixed4 xyca = tex2D(_XYCAMap, i.uv);
                fixed alpha = (_HasXycaMap > 0.5) ? (1.0 - xyca.a) : tex2D(_MainTex, i.uv).a;
                clip(alpha - _Cutoff);
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
