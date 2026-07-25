// Temporal Accumulation //
#version 430 compatibility
#include Utility/Common.glsl

#define PASS_STYLE_COMPOSITE
#define PASS_FRAGMENT

// Textures //
uniform sampler2D depthtex0; // Solid + Transparent

uniform sampler2D colortex0; // Raster Albedo

uniform sampler2D colortex3; // Accumulation
uniform sampler2D colortex4; // Previous Depth

#ifdef Post_SVGF
uniform sampler2D colortex10; // SVGF History Color
uniform sampler2D colortex11; // SVGF History Variance/Depth/Normal/Age
#endif

uniform sampler2D colortex5; // Screen normals

uniform sampler2D colortex7; // Volume Lighting
uniform sampler2D colortex8; // Direct Lighting
uniform sampler2D colortex9; // Global Illumination

// In //
in vec2 FragCoord;

// Out //
/* RENDERTARGETS: 0,3,4 */
layout(location = 0) out vec4 AccumulatedColor;
layout(location = 1) out vec4 StoreColor;
layout(location = 2) out float StoreDepth; // Depth
#ifdef Post_SVGF
/* RENDERTARGETS: 0,3,4,10,11 */
layout(location = 3) out vec4 SVGF_ColorHistory;
layout(location = 4) out vec4 SVGF_HistoryData; // .rgb = Normal, .a packed with Variance/Depth/Age
#endif
/*
    const int colortex3Format = RGBA16F;
    const bool colortex3Clear = false;

    const int colortex4Format = R16;
    const bool colortex4Clear = false;
    
    #ifdef Post_SVGF
    const int colortex10Format = RGBA16F;
    const bool colortex10Clear = false;
    
    const int colortex11Format = RGBA16F;
    const bool colortex11Clear = false;
    #endif
*/

// Includes //
#include Utility/SpaceConversion.glsl
#include Utility/Blur.glsl
#ifdef Post_SVGF
    #include Utility/SVGF.glsl
#endif

// Code //
#ifdef Post_Denoising_Surfaces
// Edge-aware (depth + normal weighted) spatial blur for the raw, per-frame
// direct light / GI signal. Rejects samples that belong to a different
// surface so lighting doesn't bleed across geometric edges.
vec3 Denoise_GetSample(sampler2D Texture, vec2 Coord, float Radius, int Samples, float CenterDepth, vec3 CenterNormal){
    float nOffset = RN_IGN_GetFloat();
    float aOffset = RN_IGN_GetFloat();

    const float Phi = (1.0 + sqrt(5.0)) / 2.0; // Golden Ratio
    float AngleStep = 2.0*Pi * (1.0 - 1.0/Phi);
    vec2 Step = Radius / ScreenSize;

    vec3 Total = texture(Texture, Coord).rgb;
    float WeightSum = 1.0;

    for (int n = 0; n < Samples; n++){
        float i = n + nOffset;
        float Offset = sqrt(i / (Samples + nOffset));
        float Angle = (AngleStep * i) + (aOffset * 2.0*Pi);
        vec2 SampleOffset = pow(Offset, 2.0) * Step * vec2(sin(Angle), cos(Angle));
        vec2 SampleCoord = Coord + SampleOffset;

        float SampleDepth = LinearizeDepthFast(texture(depthtex0, SampleCoord).r);
        vec3 SampleNormal = normalize(texture(colortex5, SampleCoord).rgb * 2.0 - 1.0);

        float DepthWeight = exp(-abs(SampleDepth - CenterDepth) * 8.0 / max(CenterDepth, 1.0));
        float NormalWeight = pow(max(dot(SampleNormal, CenterNormal), 0.0), 24.0);
        float Weight = DepthWeight * NormalWeight;

        Total += texture(Texture, SampleCoord).rgb * Weight;
        WeightSum += Weight;
    }

    return Total / max(WeightSum, 0.0001);
}
#endif

void main(){
    // Get sample position from the previous frame
    vec3 ScreenPos = vec3(FragCoord, texture(depthtex0, FragCoord).r);
    vec3 PrevScreenPos = SC_ScreenToPrevScreen(ScreenPos);

    float LinearDepth = LinearizeDepthFast(ScreenPos.z);
    float PrevDepth = texture(colortex4, PrevScreenPos.xy).r;
    float PrevLinearDepth = LinearizeDepthFast(PrevDepth);

    vec3 ViewDir = normalize(SC_ScreenToRelative(ScreenPos));
    vec3 PrevViewDir = normalize(SC_PrevScreenToRelative(PrevScreenPos));

    vec3 Normal = normalize(texture(colortex5, ScreenPos.xy).rgb * 2.0 - 1.0);
    vec3 PrevNormal = normalize(texture(colortex5, PrevScreenPos.xy).rgb * 2.0 - 1.0);

    // Clamp to prevent floating point errors
    float HistoryWeight = 1.0 - (1.0 / min(Post_TA, int((1.0 / (1.0 - texture(colortex3, PrevScreenPos.xy).a)) + 1.5)));
    if (
        (clamp(PrevScreenPos.xy, 0.0, 1.0) != PrevScreenPos.xy) ||
        (abs(ScreenPos.z - PrevDepth) > 0.005) || // Improve this threshold value
        (ScreenPos.z == 1.0)
    ) HistoryWeight = 0.0;

    if (HistoryWeight > 0.0){
        // History weight adjustment to prevent stretching by CyanEmber on the ShaderLabs Discord
        HistoryWeight *= dot(PrevNormal, Normal) * clamp(
            (pow2(LinearDepth) * dot(-PrevViewDir, PrevNormal)) / (pow2(PrevLinearDepth) * dot(-ViewDir, Normal)),
            0.0, 1.0
        );
    }
    
    vec3 PreviousColor = texture(colortex3, PrevScreenPos.xy).rgb;

    #ifdef Post_Denoising_Surfaces
        // Always apply a base amount of spatial denoising so the image looks
        // clean from frame 1 (no "wait for it to clear up" period), then ease
        // off as the temporal history converges so detail isn't lost once
        // the accumulation has caught up.
        float SurfaceDenoiseStrength = clamp(1.15 - HistoryWeight, 0.12, 1.0);
        vec3 CombinedColor;
        if (ScreenPos.z != 1.0){
            vec3 DirectDenoised = Denoise_GetSample(colortex8, FragCoord, Post_Denoising_Surfaces_Radius, Post_Denoising_Surfaces_Samples, LinearDepth, Normal);
            vec3 GlobalDenoised = Denoise_GetSample(colortex9, FragCoord, Post_Denoising_Surfaces_Radius, Post_Denoising_Surfaces_Samples, LinearDepth, Normal);
            vec3 DirectRaw = texture(colortex8, FragCoord).rgb;
            vec3 GlobalRaw = texture(colortex9, FragCoord).rgb;
            CombinedColor = mix(DirectRaw + GlobalRaw, DirectDenoised + GlobalDenoised, SurfaceDenoiseStrength);
        } else {
            CombinedColor = texture(colortex8, FragCoord).rgb + texture(colortex9, FragCoord).rgb;
        }
    #else
        vec3 CombinedColor = texture(colortex8, FragCoord).rgb + texture(colortex9, FragCoord).rgb;
    #endif

    // Apply SVGF denoising if enabled
    #ifdef Post_SVGF
        if (ScreenPos.z != 1.0){
            // Reconstruct previous SVGF history
            SVGF_History PreviousSVGF;
            vec4 PrevHistoryData = texture(colortex11, PrevScreenPos.xy);
            PreviousSVGF.Color = texture(colortex10, PrevScreenPos.xy).rgb;
            PreviousSVGF.Normal = PrevHistoryData.rgb;
            PreviousSVGF.Variance = PrevHistoryData.a;
            PreviousSVGF.Depth = LinearizeDepthFast(texture(colortex4, PrevScreenPos.xy).r);
            PreviousSVGF.Age = int(PrevHistoryData.a * 255.0); // Packed age
            
            // Apply A-SVGF or standard SVGF
            #ifdef Post_SVGF_Method_ASVGF
                SVGF_History Result = ASVGF_Process(
                    colortex8, FragCoord, PreviousSVGF,
                    Post_SVGF_SpatialRadius_Min, Post_SVGF_SpatialRadius_Max, Post_SVGF_SpatialSamples
                );
            #else
                SVGF_History Result = SVGF_Process(
                    colortex8, FragCoord, PreviousSVGF,
                    Post_SVGF_SpatialRadius_Min, Post_SVGF_SpatialSamples, 0.9
                );
            #endif
            
            // Add global illumination and store results
            vec3 GIColor = texture(colortex9, FragCoord).rgb;
            #ifdef Post_Denoising_Surfaces
                GIColor = Denoise_GetSample(colortex9, FragCoord, Post_Denoising_Surfaces_Radius, Post_Denoising_Surfaces_Samples, LinearDepth, Normal);
            #endif
            
            SVGF_ColorHistory = vec4(Result.Color + GIColor, 1.0);
            SVGF_HistoryData = vec4(Result.Normal, Result.Variance);
            
            // Use SVGF result for final color
            StoreColor = vec4(Result.Color + GIColor, HistoryWeight);
        } else {
            SVGF_ColorHistory = vec4(CombinedColor, 1.0);
            SVGF_HistoryData = vec4(Normal, 0.0);
        }
    #endif

    StoreColor = vec4(mix(CombinedColor, PreviousColor, HistoryWeight), HistoryWeight);
    StoreDepth = texture(depthtex0, FragCoord).r;

    #ifdef Post_Tonemap
        AccumulatedColor.rgb = clamp(LinearToSRGB(Tonemap_ACES(StoreColor.rgb * Post_Exposure)), 0.0, 1.0);
    #else
        AccumulatedColor.rgb = clamp(LinearToSRGB(StoreColor.rgb), 0.0, 1.0); // Don't know how values are negative
    #endif
    if (ScreenPos.z != 1.0) AccumulatedColor.rgb *= texture(colortex0, FragCoord).rgb;

    #ifdef Post_Denoising_Volumes
        vec4 VolumeLight = vec4(Blur_GetSample(colortex7, FragCoord, Post_Denoising_Volumes_Radius, Post_Denoising_Volumes_Samples), texture(colortex7, FragCoord).a);
    #else
        vec4 VolumeLight = texture(colortex7, FragCoord);
    #endif
    VolumeLight.rgb = LinearToSRGB(VolumeLight.rgb);

    if (ScreenPos.z == 1.0){
        AccumulatedColor.rgb += VolumeLight.rgb;
    } else {
        AccumulatedColor.rgb = mix(AccumulatedColor.rgb, VolumeLight.rgb, VolumeLight.a);
    }
}