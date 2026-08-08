#version 410 core
in vec3 vNormal;
in vec3 vFragPos;
in vec3 vColor;

uniform vec3 uLightDir;    // direction light is traveling, e.g. normalize({-0.3, -1.0, -0.2})
uniform vec3 uLightColor;  // e.g. {1.0, 1.0, 0.95}
uniform vec3 uAmbientColor; // e.g. {0.3, 0.3, 0.35}

out vec4 FragColor;

void main() {
    vec3 norm = normalize(vNormal);
    float diff = max(dot(norm, -uLightDir), 0.0);

    vec3 ambient = uAmbientColor;
    vec3 diffuse = diff * uLightColor;

    vec3 result = (ambient + diffuse) * vColor;
    FragColor = vec4(result, 1.0);
}