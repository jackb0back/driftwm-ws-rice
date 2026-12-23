precision highp float;

varying vec2 v_coords;
uniform vec2 size;
uniform vec2 u_camera;
uniform float u_time;

// ── Float-based hash ────────────────────────────────────────────────────────
float hash(vec2 p) {
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

// Gradient direction that rotates — each cell rotates at its own speed
vec2 gradientDir(vec2 p, float t) {
    float h = hash(p);
    float angle = h * 6.28318 + t * (h * 0.4 + 0.2);
    return vec2(cos(angle), sin(angle));
}

// ── Single octave of Perlin noise ───────────────────────────────────────────
float perlin(vec2 p, float t) {
    vec2 i = floor(p);
    vec2 f = p - i;
    // 6t^5 - 15t^4 + 10t^3
    vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float v00 = dot(gradientDir(i + vec2(0.0, 0.0), t), f);
    float v10 = dot(gradientDir(i + vec2(1.0, 0.0), t), f - vec2(1.0, 0.0));
    float v01 = dot(gradientDir(i + vec2(0.0, 1.0), t), f - vec2(0.0, 1.0));
    float v11 = dot(gradientDir(i + vec2(1.0, 1.0), t), f - vec2(1.0, 1.0));

    return mix(mix(v00, v10, u.x), mix(v01, v11, u.x), u.y);
}

// ── 4-octave FBM ────────────────────────────────────────────────────────────
float fbm4(vec2 p, float t) {
    float v = 0.0;
    float a = 0.45;
    float f = 1.0;
    for (int i = 0; i < 4; i++) {
        v += perlin(p * f, t) * a;
        a *= 0.45;
        f *= 2.0;
    }
    return v;
}

// ── 6-octave FBM ────────────────────────────────────────────────────────────
float fbm6(vec2 p, float t) {
    float v = 0.0;
    float a = 0.35;
    float f = 1.0;
    for (int i = 0; i < 6; i++) {
        v += perlin(p * f, t) * a;
        a *= 0.35;
        f *= 2.0;
    }
    return v;
}

// ── Wave shaping ────────────────────────────────────────────────────────────
float triangleWave(float x) {
    return abs(fract(x) * 2.0 - 1.0);
}

// ── Main ────────────────────────────────────────────────────────────────────
void main() {
    // Screen-space with u_camera scrolling, zoom-independent
    vec2 pos = v_coords + u_camera / size;
    pos.x *= size.x / size.y;

    float t = u_time * 0.25;

    float n1 = fbm4(pos, t);
    n1 = n1 * 0.5 + 0.5;

    // Triangle wave, no easing — sharper, less glow
    float wave = triangleWave(n1 * 5.0);

    // Sharp invert: bright cores, dark falloff
    float blob = clamp(0.6 / (wave + 0.001), 0.0, 1.0);

    // Detail layer
    float n2 = fbm6(pos, t * 1.3);
    n2 = n2 * 0.5 + 0.5;
    float detail = clamp(0.4 / (triangleWave(n2 * 4.0) + 0.001), 0.0, 1.0);

    // Composite — keep overall brightness low
    float gray = blob * 0.5 + detail * 0.1;

    // Map to dark palette: deep black → muted gray
    vec3 color = mix(vec3(0.02), vec3(0.50), gray * gray);

    gl_FragColor = vec4(color, 1.0);
}