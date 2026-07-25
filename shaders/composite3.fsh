// Post Processing //
#version 430 compatibility
#include Utility/Common.glsl

#define PASS_STYLE_COMPOSITE
#define PASS_FRAGMENT

// Textures //
uniform sampler2D depthtex1;
uniform sampler2D colortex0;

uniform sampler2D colortex5;
uniform sampler2D colortex6;

// Uniforms //
uniform float centerDepthSmooth;

// In //
in vec2 FragCoord;

// Out //
/* RENDERTARGETS: 0 */
layout(location = 0) out vec4 FragColor;

// Includes //
#include Utility/SpaceConversion.glsl
#include Utility/Blur.glsl

// Code //
#ifdef Post_AA
// Lightweight edge-directed AA (FXAA-style luma edge detection + directional blend).
// Runs on the final LDR image to smooth jagged edges since this pack has no AA yet.
vec3 AA_GetSample(sampler2D Tex, vec2 UV){
    vec2 TexelSize = 1.0 / ScreenSize;

    vec3 ColorNW = texture(Tex, UV + vec2(-1.0,-1.0)*TexelSize).rgb;
    vec3 ColorNE = texture(Tex, UV + vec2( 1.0,-1.0)*TexelSize).rgb;
    vec3 ColorSW = texture(Tex, UV + vec2(-1.0, 1.0)*TexelSize).rgb;
    vec3 ColorSE = texture(Tex, UV + vec2( 1.0, 1.0)*TexelSize).rgb;
    vec3 ColorM  = texture(Tex, UV).rgb;

    const vec3 LumaWeight = vec3(0.299, 0.587, 0.114);
    float LumaNW = dot(ColorNW, LumaWeight);
    float LumaNE = dot(ColorNE, LumaWeight);
    float LumaSW = dot(ColorSW, LumaWeight);
    float LumaSE = dot(ColorSE, LumaWeight);
    float LumaM  = dot(ColorM,  LumaWeight);

    float LumaMin = min(LumaM, min(min(LumaNW,LumaNE), min(LumaSW,LumaSE)));
    float LumaMax = max(LumaM, max(max(LumaNW,LumaNE), max(LumaSW,LumaSE)));

    vec2 EdgeDir;
    EdgeDir.x = -((LumaNW+LumaNE)-(LumaSW+LumaSE));
    EdgeDir.y =  ((LumaNW+LumaSW)-(LumaNE+LumaSE));

    float DirReduce = max((LumaNW+LumaNE+LumaSW+LumaSE)*0.03125, 0.0078);
    float RcpDirMin = 1.0/(min(abs(EdgeDir.x), abs(EdgeDir.y))+DirReduce);
    EdgeDir = clamp(EdgeDir*RcpDirMin, -8.0, 8.0) * TexelSize;

    vec3 ResultA = 0.5*(
        texture(Tex, UV+EdgeDir*(1.0/3.0-0.5)).rgb +
        texture(Tex, UV+EdgeDir*(2.0/3.0-0.5)).rgb
    );
    vec3 ResultB = ResultA*0.5+0.25*(
        texture(Tex, UV+EdgeDir*-0.5).rgb +
        texture(Tex, UV+EdgeDir*0.5).rgb
    );

    float LumaB = dot(ResultB, LumaWeight);
    return (LumaB < LumaMin || LumaB > LumaMax) ? ResultA : ResultB;
}
#endif

void main(){
    FragColor = texture(colortex0, FragCoord);

    #ifdef Post_AA
        FragColor.rgb = AA_GetSample(colortex0, FragCoord);
    #endif

    #ifdef Post_DOF
        float focus = abs(pow(LinearizeDepthFast(centerDepthSmooth), 0.5) - pow(LinearizeDepthFast(texture(depthtex1, FragCoord).r) , 0.5));
        focus = clamp(focus, 0.0, 1.0);
        FragColor.rgb = Blur_GetSample(colortex0, FragCoord, focus*Post_DOF_Strength*10.0, Post_DOF_Samples);
    #endif

    #ifdef Post_Tonemap
        FragColor.rgb = ApplySaturation(FragColor.rgb, Post_Saturation);
        FragColor.rgb = ApplyContrast(FragColor.rgb, Post_Contrast);
    #endif

    #ifdef Post_Vignette
        vec2 VignetteCoord = (FragCoord - 0.5) * 2.0;
        float VignetteFalloff = 1.0 - dot(VignetteCoord, VignetteCoord) * 0.25 * Post_Vignette_Strength;
        FragColor.rgb *= clamp(VignetteFalloff, 0.0, 1.0);
    #endif

    //FragColor.rgb = texture(colortex6, FragCoord).rga;
}