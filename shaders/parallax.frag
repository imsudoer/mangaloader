#version 320 es

precision highp float;

#include <flutter/runtime_effect.glsl>

uniform vec4 uDest;
uniform float uShift;
uniform float uStrength;
uniform vec2 uAxis;
uniform sampler2D uTexture;
uniform sampler2D uDepth;

out vec4 fragColor;

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 destSize = max(uDest.zw, vec2(1.0));
  vec2 uv = (frag - uDest.xy) / destSize;
  if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
    fragColor = vec4(0.0);
    return;
  }
  float depth = texture(uDepth, uv).r;
  float offset = uShift * uStrength * (depth - 0.5) * 2.0;
  vec2 shifted = clamp(uv + (uAxis * offset) / destSize, vec2(0.0), vec2(1.0));
  fragColor = texture(uTexture, shifted);
}
