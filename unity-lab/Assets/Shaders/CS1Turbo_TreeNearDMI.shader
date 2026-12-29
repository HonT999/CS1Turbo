// Clean-room Unity 5.6.7f1 DX11 instanced tree shader (Near mesh, DrawMeshInstanced SM 3.5 fallback).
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
                float2 uv : TEXCOORD0;
                UNITY_VERTEX_INPUT_INSTANCE_ID
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float4 lightUV : TEXCOORD1;
                UNITY_FOG_COORDS(2)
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
                o.lightUV = ComputeScreenPos(o.pos);
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                UNITY_SETUP_INSTANCE_ID(i);
                fixed4 tex = tex2D(_MainTex, i.uv);
                clip(tex.a - _Cutoff);
                fixed4 instCol = UNITY_ACCESS_INSTANCED_PROP(_Color);
                fixed3 albedo = tex.rgb * instCol.rgb;
                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif
                fixed3 col = albedo * (light.rgb + unity_AmbientSky.rgb * 0.35) + light.a * 0.06;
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
