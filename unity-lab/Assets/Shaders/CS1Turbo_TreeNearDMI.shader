// Clean-room Unity 5.6.7f1 DX11 instanced tree shader (Near mesh, DrawMeshInstanced SM 3.5 fallback).
// Upgraded Wave 4: _XYSMap normal/spec sampling, _DisableRuined hook, ShadeSH9 day/night ambient.
// Uses Unity 5.6 1-argument UNITY_ACCESS_INSTANCED_PROP.
Shader "CS1Turbo/TreeNearInstancedDMI"
{
    Properties
    {
        _MainTex ("Albedo (RGBA)", 2D) = "white" {}
        _XYSMap ("XYS Map (Normal/Spec)", 2D) = "bump" {}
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
            sampler2D _XYSMap;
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

            float3 ApplyXysNormal(float3 geoN, float3 xys)
            {
                float2 nxy = xys.xy * 2.0 - 1.0;
                float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
                float3 up = abs(geoN.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                float3 tangent = normalize(cross(up, geoN));
                float3 bitangent = cross(geoN, tangent);
                float3 perturbed = tangent * nxy.x + bitangent * nxy.y + geoN * nz;
                float isWhite = step(1.92, xys.r + xys.g);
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
            #pragma target 3.5
            #pragma multi_compile_instancing
            #pragma multi_compile_fog
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _XYSMap;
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
                clip(tex.a - _Cutoff);
                fixed3 xys = tex2D(_XYSMap, i.uv).rgb;
                fixed4 instCol = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float disableRuined = UNITY_ACCESS_INSTANCED_PROP(_DisableRuined);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.localY)), 1.0, saturate(disableRuined));
                fixed3 albedo = tex.rgb * instCol.rgb * rootAO;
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
            #pragma target 3.5
            #pragma multi_compile_fwdbase
            #pragma multi_compile_instancing
            #pragma multi_compile_fog
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "AutoLight.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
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
                clip(tex.a - _Cutoff);
                fixed4 instCol = UNITY_ACCESS_INSTANCED_PROP(_Color);
                float disableRuined = UNITY_ACCESS_INSTANCED_PROP(_DisableRuined);
                float rootAO = lerp(lerp(0.90, 1.0, smoothstep(0.0, 1.5, i.localY)), 1.0, saturate(disableRuined));
                fixed3 albedo = tex.rgb * instCol.rgb * rootAO;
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
            #pragma target 3.5
            #pragma multi_compile_shadowcaster
            #pragma multi_compile_instancing
            #include "UnityCG.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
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
                fixed alpha = tex2D(_MainTex, i.uv).a;
                clip(alpha - _Cutoff);
                SHADOW_CASTER_FRAGMENT(i)
            }
            ENDCG
        }
    }
    FallBack Off
}
