#version 330 core
layout(std140) uniform CameraBlock {
    mat4 uViewProj;
    mat4 uView;
    mat4 uProjection;
    mat4 uInvViewProj;
    vec3 uCamPos; float uTime;
    vec2 uResolution; float uNear; float uFar;
    mat4 uLastViewProj;
    vec4 uTemporal;
};
layout (location = 0) in vec3 aPos;
layout (location = 1) in vec3 aNormal;
layout (location = 2) in vec2 aUV;
layout (location = 3) in vec4 aJoints;
layout (location = 4) in vec4 aWeights;
uniform mat4 uModel;
uniform mat4 uLightSpace;
uniform int  uIsSkinned;
uniform mat4 uBones[128];
out vec3 vWorldPos;
out vec3 vNormal;
out vec2 vUV;
out vec4 vLightSpacePos;
void main() {
    mat4 skin = mat4(1.0);
    if (uIsSkinned != 0) {
        ivec4 j = clamp(ivec4(aJoints + 0.5), 0, 127);
        skin = aWeights.x * uBones[j.x] + aWeights.y * uBones[j.y] + aWeights.z * uBones[j.z] + aWeights.w * uBones[j.w];
    }
    vec4 world = uModel * (skin * vec4(aPos, 1.0));
    vWorldPos = world.xyz;
    vNormal = normalize(mat3(transpose(inverse(uModel))) * (mat3(skin) * aNormal));
    vUV = aUV;
    vLightSpacePos = uLightSpace * world;
    gl_Position = uViewProj * world;
}
