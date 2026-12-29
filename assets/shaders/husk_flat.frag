#version 330 core
layout (location = 0) out vec4 FragColor;
layout (location = 1) out uint FragEntityID;

in vec3 vWorldPos;
in vec3 vNormal;
in vec2 vUV;

uniform vec3 uColor;
uniform uint uEntityID;
uniform int uSelected;

vec3 ToLinear(vec3 c) {
    return mix(c / 12.92, pow(max((c + 0.055) / 1.055, vec3(0.0)), vec3(2.4)), step(vec3(0.04045), c));
}

void main() {
    vec3 c = ToLinear(uColor);
    if (uSelected != 0) c = mix(c, vec3(0.05, 0.45, 1.0), 0.24);
    FragColor = vec4(c, 1.0);
    FragEntityID = uEntityID;
}
