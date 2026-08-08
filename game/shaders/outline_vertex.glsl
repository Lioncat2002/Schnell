// outline.vert
#version 410 core
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;

uniform mat4 uModel, uView, uProjection;
uniform float uOutlineThickness;

void main() {
    vec3 inflated = aPos + aNormal * 0.07;// add the outline thickness
    gl_Position = uProjection * uView * uModel * vec4(inflated, 1.0);
}