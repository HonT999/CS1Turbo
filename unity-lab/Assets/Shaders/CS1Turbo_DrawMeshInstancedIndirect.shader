Shader "CS1TurboLab/DrawMeshInstancedIndirect"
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
            #pragma target 4.5
            #include "UnityCG.cginc"

            struct CS1InstanceData
            {
                float4 posScale; // xyz = world pos, w = uniform scale
                float4 colorYaw; // rgb = linear color, a = yaw (rad)
            };

            StructuredBuffer<CS1InstanceData> _CS1Instances;
            float _Shininess;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                uint instanceID : SV_InstanceID;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float3 worldNormal : TEXCOORD0;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1InstanceData inst = _CS1Instances[v.instanceID];
                float s = sin(inst.colorYaw.a);
                float c = cos(inst.colorYaw.a);
                float3 scaled = v.vertex.xyz * inst.posScale.w;
                float3 wPos;
                wPos.x = inst.posScale.x + scaled.x * c + scaled.z * s;
                wPos.y = inst.posScale.y + scaled.y;
                wPos.z = inst.posScale.z - scaled.x * s + scaled.z * c;
                float3 wNrm;
                wNrm.x = v.normal.x * c + v.normal.z * s;
                wNrm.y = v.normal.y;
                wNrm.z = -v.normal.x * s + v.normal.z * c;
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
            #pragma target 4.5
            #include "UnityCG.cginc"

            struct CS1InstanceData
            {
                float4 posScale;
                float4 colorYaw;
            };

            StructuredBuffer<CS1InstanceData> _CS1Instances;
            sampler2D _MainTex;
            float4 _MainTex_ST;
            sampler2D _LightBuffer;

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
                fixed3 instCol : COLOR;
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1InstanceData inst = _CS1Instances[v.instanceID];
                float s = sin(inst.colorYaw.a);
                float c = cos(inst.colorYaw.a);
                float3 scaled = v.vertex.xyz * inst.posScale.w;
                float3 wPos;
                wPos.x = inst.posScale.x + scaled.x * c + scaled.z * s;
                wPos.y = inst.posScale.y + scaled.y;
                wPos.z = inst.posScale.z - scaled.x * s + scaled.z * c;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.lightUV = ComputeScreenPos(o.pos);
                o.instCol = inst.colorYaw.rgb;
                return o;
            }

            fixed4 frag(v2f i) : SV_Target
            {
                fixed4 albedo = tex2D(_MainTex, i.uv) * fixed4(i.instCol, 1.0);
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
            #pragma target 4.5
            #pragma multi_compile_fwdbase
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "AutoLight.cginc"

            struct CS1InstanceData
            {
                float4 posScale;
                float4 colorYaw;
            };

            StructuredBuffer<CS1InstanceData> _CS1Instances;
            sampler2D _MainTex;
            float4 _MainTex_ST;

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
            };

            v2f vert(appdata v)
            {
                v2f o;
                CS1InstanceData inst = _CS1Instances[v.instanceID];
                float s = sin(inst.colorYaw.a);
                float c = cos(inst.colorYaw.a);
                float3 scaled = v.vertex.xyz * inst.posScale.w;
                float3 wPos;
                wPos.x = inst.posScale.x + scaled.x * c + scaled.z * s;
                wPos.y = inst.posScale.y + scaled.y;
                wPos.z = inst.posScale.z - scaled.x * s + scaled.z * c;
                float3 wNrm;
                wNrm.x = v.normal.x * c + v.normal.z * s;
                wNrm.y = v.normal.y;
                wNrm.z = -v.normal.x * s + v.normal.z * c;
                o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldNormal = normalize(wNrm);
                o.instCol = inst.colorYaw.rgb;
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
                fixed4 albedo = tex2D(_MainTex, i.uv) * fixed4(i.instCol, 1.0);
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
            #pragma target 4.5
            #pragma multi_compile_shadowcaster
            #include "UnityCG.cginc"

            struct CS1InstanceData
            {
                float4 posScale;
                float4 colorYaw;
            };

            StructuredBuffer<CS1InstanceData> _CS1Instances;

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

            v2f vert(appdata v)
            {
                v2f o;
                UNITY_INITIALIZE_OUTPUT(v2f, o);
                CS1InstanceData inst = _CS1Instances[v.instanceID];
                float s = sin(inst.colorYaw.a);
                float c = cos(inst.colorYaw.a);
                float3 scaled = v.vertex.xyz * inst.posScale.w;
                float3 wPos;
                wPos.x = inst.posScale.x + scaled.x * c + scaled.z * s;
                wPos.y = inst.posScale.y + scaled.y;
                wPos.z = inst.posScale.z - scaled.x * s + scaled.z * c;
                float3 wNrm;
                wNrm.x = v.normal.x * c + v.normal.z * s;
                wNrm.y = v.normal.y;
                wNrm.z = -v.normal.x * s + v.normal.z * c;
                #ifdef SHADOWS_CUBE
                    o.vec = wPos - _LightPositionRange.xyz;
                    o.pos = mul(UNITY_MATRIX_VP, float4(wPos, 1.0));
                #else
                    // Avoid UnityClipSpaceShadowCasterPos() because it multiplies by unity_ObjectToWorld
                    // (which is NOT reset to identity for DrawMeshInstancedIndirect without procedural:setup in Unity 5.6).
                    float4 wp = float4(wPos, 1.0);
                    if (unity_LightShadowBias.z != 0.0)
                    {
                        float3 wn = normalize(wNrm);
                        float3 wl = normalize(UnityWorldSpaceLightDir(wp.xyz));
                        float shadowCos = dot(wn, wl);
                        float shadowSine = sqrt(max(0.0, 1.0 - shadowCos * shadowCos));
                        float normalBias = unity_LightShadowBias.z * shadowSine;
                        wp.xyz -= wn * normalBias;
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
