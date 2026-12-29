#version 330 core
#include "velvet"
layout (location = 0) out vec4 FragColor;
layout (location = 1) out uint FragEntityID;

in vec3 vWorldPos;
in vec3 vNormal;
in vec2 vUV;

uniform uint uEntityID;
uniform int uSelected;

float GridLine(vec2 p, float s, float t) {
    vec2 q = p / s;
    vec2 f = max(fwidth(q), vec2(0.0001));
    vec2 a = abs(fract(q - 0.5) - 0.5);
    vec2 l = 1.0 - smoothstep(vec2(t / s), vec2(t / s) + f * 1.4, a);
    return max(l.x, l.y) * (1.0 - smoothstep(0.16, 0.5, max(f.x, f.y)));
}

void main() {
    vec3 n = normalize(vNormal);
    if (InsideCraterCutout(vWorldPos, n.y)) discard;
    vec3 albedo = vec3(0.56, 0.60, 0.64);
    if (n.y < 0.5) {
        albedo *= 0.72;
    } else {
        albedo = mix(albedo, vec3(0.49, 0.53, 0.57), GridLine(vWorldPos.xz, 1.0, 0.015));
        albedo = mix(albedo, vec3(0.39, 0.43, 0.47), GridLine(vWorldPos.xz, 4.0, 0.032));
    }
    albedo *= CraterRimShade(vWorldPos, n.y);

    SurfaceData s = NewSurface(ToLinear(albedo), n);
    s.roughness = 0.46;
    s.clearcoat = 0.22;
    s.clearcoatRoughness = 0.14;
    s.caustics = 0.0;
    s.emissive = vec3(0.0);

    vec3 c = ApplyAtmosphere(ShadeSurface(s, vWorldPos), vWorldPos);
    if (uSelected != 0) c = mix(c, vec3(0.05, 0.45, 1.0), 0.12);
    FragColor = vec4(c, 1.0);
    FragEntityID = uEntityID;
}
