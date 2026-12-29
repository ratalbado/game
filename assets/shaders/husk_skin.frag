#version 330 core
#include "velvet"
layout (location = 0) out vec4 FragColor;
layout (location = 1) out uint FragEntityID;

in vec3 vWorldPos;
in vec3 vNormal;
in vec2 vUV;

uniform sampler2D uAlbedoMap;
uniform uint uEntityID;
uniform int uSelected;

void main() {
    ivec2 sz = textureSize(uAlbedoMap, 0);
    ivec2 tc = clamp(ivec2(floor(vUV * vec2(sz))), ivec2(0), sz - ivec2(1));
    vec3 texel = texelFetch(uAlbedoMap, tc, 0).rgb;

    SurfaceData s = NewSurface(texel, normalize(vNormal));
    s.roughness = 0.72;
    s.specular = 0.28;
    s.caustics = 0.0;
    s.emissive = texel * 0.14; // Keeps pixel colors crisp & readable inside sunlit shadows

    vec3 c = ApplyAtmosphere(ShadeSurface(s, vWorldPos), vWorldPos);
    if (uSelected != 0) c = mix(c, vec3(0.05, 0.45, 1.0), 0.24);
    FragColor = vec4(c, 1.0);
    FragEntityID = uEntityID;
}
