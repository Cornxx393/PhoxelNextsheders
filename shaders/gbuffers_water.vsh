// Needs rewrite //
#version 430 compatibility
#include Utility/Common.glsl

#define PASS_STYLE_GBUFFERS
#define PASS_VERTEX

// In //
in vec3 mc_Entity;
in vec4 at_tangent;

// Out //
out vec2 TexCoord;
out vec4 GLColor;

out vec3 Normal;
out mat3 TBN;

out vec3 WorldPosition;
out float WaveHeight;

flat out int BlockID;

// Includes //
#include Utility/SpaceConversion.glsl

// Constants //
const float WaveAmplitude = 0.15;      // Tinggi gelombang
const float WaveSpeed1 = 1.2;          // Kecepatan gelombang 1
const float WaveSpeed2 = 0.8;          // Kecepatan gelombang 2
const float Wavelength1 = 8.0;         // Panjang gelombang 1
const float Wavelength2 = 12.0;        // Panjang gelombang 2
const float WaveDirection1 = 0.5;      // Arah gelombang 1 (radians)
const float WaveDirection2 = 2.1;      // Arah gelombang 2 (radians)

// Code //
mat3 CalculateTBN() {
    vec3 bitangent = cross(at_tangent.xyz, gl_Normal);
    return mat3(at_tangent.xyz, bitangent, gl_Normal);
}

float CalculateWaveHeight(vec3 position, float time) {
    // Gelombang sinusoidal utama dengan dua arah berbeda
    vec2 dir1 = vec2(cos(WaveDirection1), sin(WaveDirection1));
    vec2 dir2 = vec2(cos(WaveDirection2), sin(WaveDirection2));
    
    float wave1 = sin(dot(position.xz, dir1) / Wavelength1 + time * WaveSpeed1);
    float wave2 = sin(dot(position.xz, dir2) / Wavelength2 + time * WaveSpeed2);
    
    // Kombinasi gelombang dengan amplitudo berbeda
    float height = wave1 * WaveAmplitude + wave2 * (WaveAmplitude * 0.6);
    
    // Tambahkan harmonik untuk detail lebih
    float harmonic = sin(dot(position.xz, dir1) / (Wavelength1 * 0.5) + time * WaveSpeed1 * 1.5) * (WaveAmplitude * 0.3);
    
    return height + harmonic;
}

void main() {
	gl_Position = ftransform();
	TexCoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
	GLColor = gl_Color;

    // Hitung posisi dunia awal
    vec3 initialWorldPos = EyeCameraPosition + mat3(gbufferModelViewInverse) * (gl_ModelViewMatrix*gl_Vertex).xyz;
    
    // Hitung tinggi gelombang
    float time = frameTimeCounter;
    float waveHeight = CalculateWaveHeight(initialWorldPos, time);
    WaveHeight = waveHeight;
    
    // Aplikasikan displacement ke vertex (hanya axis Y)
    vec3 displacedWorldPos = initialWorldPos;
    displacedWorldPos.y += waveHeight;
    
    // Transformasi kembali ke view space untuk gl_Position
    vec4 displacedViewPos = gbufferModelView * vec4(displacedWorldPos - EyeCameraPosition, 1.0);
    gl_Position = gbufferProjection * displacedViewPos;
    
    // Update Normal untuk memperhitungkan slope gelombang
    float sampleOffset = 0.1;
    float heightRight = CalculateWaveHeight(initialWorldPos + vec3(sampleOffset, 0.0, 0.0), time);
    float heightForward = CalculateWaveHeight(initialWorldPos + vec3(0.0, 0.0, sampleOffset), time);
    
    vec3 tangent = normalize(vec3(sampleOffset, heightRight - waveHeight, 0.0));
    vec3 bitangent = normalize(vec3(0.0, heightForward - waveHeight, sampleOffset));
    vec3 newNormal = normalize(cross(tangent, bitangent));
    
    Normal = newNormal;
	TBN = mat3(tangent, bitangent, newNormal);

	WorldPosition = displacedWorldPos;

	BlockID = int(mc_Entity.x + 0.5);
}