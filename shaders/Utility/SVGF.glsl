#define UTILITY_SVGF

// Spatiotemporal Variance-Guided Filtering (SVGF)
// Based on "A Spatiotemporal Variance-Guided Filter for Real-Time Denoising" by Schied et al.

// Dependencies //
#ifndef UTILITY_RANDOM
    #include Random.glsl
#endif
#ifndef UTILITY_SPACECONVERSION
    #include SpaceConversion.glsl
#endif

// Textures //
uniform sampler2D depthtex0;
uniform sampler2D colortex5; // Normals

// Uniforms //
uniform int frameCounter;

// Globals //
const float SVGF_Epsilon = 1e-4;
const float SVGF_MinVariance = 1e-6;

// SVGF History Structure //
struct SVGF_History {
    vec3 Color;
    float Variance;
    float Depth;
    vec3 Normal;
    int Age;
};

// Calculate variance in a local neighborhood using blue noise sampling
float SVGF_CalculateVariance(sampler2D Texture, vec2 Coord, float Radius, int Samples, vec3 CenterColor){
    float nOffset = RN_IGN_GetFloat();
    float aOffset = RN_IGN_GetFloat();
    
    const float Phi = (1.0 + sqrt(5.0)) / 2.0;
    float AngleStep = 2.0 * Pi * (1.0 - 1.0 / Phi);
    vec2 Step = Radius / ScreenSize;
    
    float TotalVariance = 0.0;
    
    for (int n = 0; n < Samples; n++){
        float i = float(n) + nOffset;
        float Offset = sqrt(i / (float(Samples) + nOffset));
        float Angle = (AngleStep * i) + (aOffset * 2.0 * Pi);
        vec2 SampleOffset = pow(Offset, 2.0) * Step * vec2(sin(Angle), cos(Angle));
        vec2 SampleCoord = Coord + SampleOffset;
        
        vec3 SampleColor = texture(Texture, SampleCoord).rgb;
        vec3 Diff = SampleColor - CenterColor;
        TotalVariance += dot(Diff, Diff);
    }
    
    return TotalVariance / float(max(Samples, 1));
}

// Edge-aware weight calculation based on depth and normal differences
float SVGF_CalculateWeight(float SampleDepth, float CenterDepth, vec3 SampleNormal, vec3 CenterNormal, float DepthSigma, float NormalSigma){
    float DepthDiff = abs(SampleDepth - CenterDepth) / max(CenterDepth, 1.0);
    float DepthWeight = exp(-DepthDiff * DepthDiff / (2.0 * DepthSigma * DepthSigma));
    
    float NormalDot = max(dot(SampleNormal, CenterNormal), 0.0);
    float NormalWeight = exp(-acos(NormalDot) * acos(NormalDot) / (2.0 * NormalSigma * NormalSigma));
    
    return DepthWeight * NormalWeight;
}

// Spatial filtering pass with variance guidance
vec3 SVGF_SpatialFilter(sampler2D Texture, vec2 Coord, float Radius, int Samples, 
                        float CenterDepth, vec3 CenterNormal, vec3 CenterColor, float CenterVariance){
    float nOffset = RN_IGN_GetFloat();
    float aOffset = RN_IGN_GetFloat();
    
    const float Phi = (1.0 + sqrt(5.0)) / 2.0;
    float AngleStep = 2.0 * Pi * (1.0 - 1.0 / Phi);
    vec2 Step = Radius / ScreenSize;
    
    vec3 FilteredColor = vec3(0.0);
    float TotalWeight = 0.0;
    
    // Adaptive sigma based on local variance
    float DepthSigma = mix(0.02, 0.1, clamp(CenterVariance * 100.0, 0.0, 1.0));
    float NormalSigma = mix(0.1, 0.5, clamp(CenterVariance * 100.0, 0.0, 1.0));
    
    for (int n = 0; n < Samples; n++){
        float i = float(n) + nOffset;
        float Offset = sqrt(i / (float(Samples) + nOffset));
        float Angle = (AngleStep * i) + (aOffset * 2.0 * Pi);
        vec2 SampleOffset = pow(Offset, 2.0) * Step * vec2(sin(Angle), cos(Angle));
        vec2 SampleCoord = Coord + SampleOffset;
        
        float SampleDepth = LinearizeDepthFast(texture(depthtex0, SampleCoord).r);
        vec3 SampleNormal = normalize(texture(colortex5, SampleCoord).rgb * 2.0 - 1.0);
        vec3 SampleColor = texture(Texture, SampleCoord).rgb;
        
        float Weight = SVGF_CalculateWeight(SampleDepth, CenterDepth, SampleNormal, CenterNormal, DepthSigma, NormalSigma);
        
        // Variance-guided weight adjustment
        float SampleVariance = SVGF_CalculateVariance(Texture, SampleCoord, Radius, min(Samples, 4), SampleColor);
        float VarianceRatio = CenterVariance / max(SampleVariance, SVGF_MinVariance);
        Weight *= clamp(VarianceRatio, 0.5, 2.0);
        
        FilteredColor += SampleColor * Weight;
        TotalWeight += Weight;
    }
    
    return (TotalWeight > SVGF_Epsilon) ? FilteredColor / TotalWeight : CenterColor;
}

// Temporal accumulation with variance-based history rejection
vec3 SVGF_TemporalAccumulate(vec3 CurrentColor, vec3 PreviousColor, float CurrentVariance, float PreviousVariance,
                              float HistoryWeight, float DepthDiff, float NormalDiff){
    // Reject history if there's a significant change
    float DepthThreshold = 0.01;
    float NormalThreshold = 0.3;
    
    if (DepthDiff > DepthThreshold || NormalDiff > NormalThreshold){
        return CurrentColor;
    }
    
    // Adaptive blending based on variance
    float VarianceRatio = CurrentVariance / max(PreviousVariance, SVGF_MinVariance);
    float AdaptiveWeight = HistoryWeight * clamp(1.0 / (1.0 + VarianceRatio), 0.3, 0.95);
    
    return mix(CurrentColor, PreviousColor, AdaptiveWeight);
}

// Full SVGF pass combining spatial and temporal filtering
SVGF_History SVGF_Process(sampler2D Texture, vec2 Coord, SVGF_History PreviousFrame,
                          float SpatialRadius, int SpatialSamples, float TemporalStrength){
    SVGF_History Result;
    
    // Get current frame data
    float CurrentDepth = LinearizeDepthFast(texture(depthtex0, Coord).r);
    vec3 CurrentNormal = normalize(texture(colortex5, Coord).rgb * 2.0 - 1.0);
    vec3 CurrentColor = texture(Texture, Coord).rgb;
    
    // Calculate current variance
    float CurrentVariance = SVGF_CalculateVariance(Texture, Coord, SpatialRadius, SpatialSamples, CurrentColor);
    
    // Get previous frame position
    vec3 ScreenPos = vec3(Coord, texture(depthtex0, Coord).r);
    vec3 PrevScreenPos = SC_ScreenToPrevScreen(ScreenPos);
    
    // Sample previous frame
    vec3 PreviousColor = vec3(0.0);
    float PreviousVariance = 0.0;
    float PreviousDepth = 0.0;
    vec3 PreviousNormal = vec3(0.0);
    int PreviousAge = 0;
    
    if (clamp(PrevScreenPos.xy, 0.0, 1.0) == PrevScreenPos.xy){
        PreviousColor = PreviousFrame.Color;
        PreviousVariance = PreviousFrame.Variance;
        PreviousDepth = PreviousFrame.Depth;
        PreviousNormal = PreviousFrame.Normal;
        PreviousAge = PreviousFrame.Age;
    }
    
    // Calculate differences
    float DepthDiff = abs(CurrentDepth - PreviousDepth) / max(CurrentDepth, 1.0);
    float NormalDiff = 1.0 - max(dot(CurrentNormal, PreviousNormal), 0.0);
    
    // Apply temporal accumulation
    float BaseHistoryWeight = 1.0 - (1.0 / float(min(Post_TA, PreviousAge + 2)));
    vec3 TemporallyFiltered = SVGF_TemporalAccumulate(
        CurrentColor, PreviousColor, CurrentVariance, PreviousVariance,
        BaseHistoryWeight, DepthDiff, NormalDiff
    );
    
    // Apply spatial filter to temporally accumulated result
    Result.Color = SVGF_SpatialFilter(
        Texture, Coord, SpatialRadius, SpatialSamples,
        CurrentDepth, CurrentNormal, TemporallyFiltered, CurrentVariance
    );
    
    // Update history
    Result.Variance = CurrentVariance;
    Result.Depth = CurrentDepth;
    Result.Normal = CurrentNormal;
    Result.Age = (DepthDiff < 0.01 && NormalDiff < 0.3) ? PreviousAge + 1 : 1;
    
    return Result;
}

// A-SVGF: Adaptive SVGF with dynamic parameter adjustment
SVGF_History ASVGF_Process(sampler2D Texture, vec2 Coord, SVGF_History PreviousFrame,
                           float MinSpatialRadius, float MaxSpatialRadius, int SpatialSamples){
    SVGF_History Result;
    
    // Get current frame data
    float CurrentDepth = LinearizeDepthFast(texture(depthtex0, Coord).r);
    vec3 CurrentNormal = normalize(texture(colortex5, Coord).rgb * 2.0 - 1.0);
    vec3 CurrentColor = texture(Texture, Coord).rgb;
    
    // Calculate current variance
    float CurrentVariance = SVGF_CalculateVariance(Texture, Coord, MinSpatialRadius, SpatialSamples, CurrentColor);
    
    // Adaptive radius based on variance
    float AdaptiveRadius = mix(MinSpatialRadius, MaxSpatialRadius, 
                               clamp(CurrentVariance * 50.0, 0.0, 1.0));
    
    // Get previous frame position
    vec3 ScreenPos = vec3(Coord, texture(depthtex0, Coord).r);
    vec3 PrevScreenPos = SC_ScreenToPrevScreen(ScreenPos);
    
    // Sample previous frame
    vec3 PreviousColor = vec3(0.0);
    float PreviousVariance = 0.0;
    float PreviousDepth = 0.0;
    vec3 PreviousNormal = vec3(0.0);
    int PreviousAge = 0;
    
    if (clamp(PrevScreenPos.xy, 0.0, 1.0) == PrevScreenPos.xy){
        PreviousColor = PreviousFrame.Color;
        PreviousVariance = PreviousFrame.Variance;
        PreviousDepth = PreviousFrame.Depth;
        PreviousNormal = PreviousFrame.Normal;
        PreviousAge = PreviousFrame.Age;
    }
    
    // Calculate differences
    float DepthDiff = abs(CurrentDepth - PreviousDepth) / max(CurrentDepth, 1.0);
    float NormalDiff = 1.0 - max(dot(CurrentNormal, PreviousNormal), 0.0);
    
    // Adaptive temporal strength based on variance and motion
    float MotionFactor = clamp(DepthDiff * 100.0 + NormalDiff * 5.0, 0.0, 1.0);
    float TemporalStrength = mix(0.95, 0.5, MotionFactor);
    
    // Apply temporal accumulation
    float BaseHistoryWeight = 1.0 - (1.0 / float(min(Post_TA, PreviousAge + 2)));
    vec3 TemporallyFiltered = SVGF_TemporalAccumulate(
        CurrentColor, PreviousColor, CurrentVariance, PreviousVariance,
        BaseHistoryWeight * TemporalStrength, DepthDiff, NormalDiff
    );
    
    // Apply adaptive spatial filter
    Result.Color = SVGF_SpatialFilter(
        Texture, Coord, AdaptiveRadius, SpatialSamples,
        CurrentDepth, CurrentNormal, TemporallyFiltered, CurrentVariance
    );
    
    // Update history
    Result.Variance = CurrentVariance;
    Result.Depth = CurrentDepth;
    Result.Normal = CurrentNormal;
    Result.Age = (DepthDiff < 0.01 && NormalDiff < 0.3) ? PreviousAge + 1 : 1;
    
    return Result;
}
