// Clean-room Unity 5.6.7f1 DX11 instanced tree LOD shader (m_lodMesh1, DrawMeshInstancedIndirect).
// Binds the same atlas textures produced by TreeManager.OnPostRender (_MainTex, _XYCAMap, _ShadowAMap,
// _ShadowMatrix, _TileRect) and consumes the shared 48-byte CS1TreeInstanceData StructuredBuffer.
Shader "CS1Turbo/TreeLodInstancedIndirect"
{
    Properties
    {
        _MainTex ("Atlas Diffuse (RGBA)", 2D) = "white" {}
        _XYCAMap ("Atlas XYCA", 2D) = "bump" {}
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
            float4 _TileRect;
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

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 wPos = inst.posScale.xyz + v.vertex.xyz * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = normalize(v.normal);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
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
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float4 lightUV : TEXCOORD1;
                UNITY_FOG_COORDS(2)
                fixed3 instCol : COLOR;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 wPos = inst.posScale.xyz + v.vertex.xyz * inst.posScale.w;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.lightUV = ComputeScreenPos(o.pos);
                o.instCol = inst.colorWind.rgb;
                UNITY_TRANSFER_FOG(o, o.pos);
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 tex = tex2D(_MainTex, i.uv);
                clip(tex.a - _Cutoff);
                fixed3 albedo = tex.rgb * i.instCol;
                half4 light = tex2Dproj(_LightBuffer, UNITY_PROJ_COORD(i.lightUV));
                #if !defined(UNITY_HDR_ON)
                    light = -log2(max(light, 1e-5));
                #endif
                fixed3 col = albedo * (light.rgb + unity_AmbientSky.rgb * 0.35) + light.a * 0.04;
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

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                CS1TreeInstanceData inst = _CS1TreeInstances[v.instanceID];
                float3 wPos = inst.posScale.xyz + v.vertex.xyz * inst.posScale.w;
                float3 wNrm = normalize(v.normal);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);

                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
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
