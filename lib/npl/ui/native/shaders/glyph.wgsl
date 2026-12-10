struct Uniforms {
  viewport: vec2<f32>,
  scale: f32,
  pad: f32,
};
struct Glyph {
  bounds: vec4<f32>,
  uv: vec4<f32>,
  color_rgba: u32,
  is_color: u32,
  clip_x: f32,
  clip_y: f32,
  clip_w: f32,
  clip_h: f32,
  pad0: f32,
  pad1: f32,
};
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> glyphs: array<Glyph>;
@group(0) @binding(2) var atlas_tex: texture_2d<f32>;
@group(0) @binding(3) var atlas_samp: sampler;
struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
  @location(1) screen_pos: vec2<f32>,
  @location(2) @interpolate(flat) idx: u32,
};
@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VsOut {
  let g = glyphs[iid];
  var corner = vec2<f32>(0.0, 0.0);
  switch (vid) {
    case 0u: { corner = vec2<f32>(0.0, 0.0); }
    case 1u: { corner = vec2<f32>(1.0, 0.0); }
    case 2u: { corner = vec2<f32>(0.0, 1.0); }
    case 3u: { corner = vec2<f32>(1.0, 0.0); }
    case 4u: { corner = vec2<f32>(1.0, 1.0); }
    default: { corner = vec2<f32>(0.0, 1.0); }
  }
  let pos = g.bounds.xy + corner * g.bounds.zw;
  let ndc = vec2<f32>((pos.x / u.viewport.x) * 2.0 - 1.0, 1.0 - (pos.y / u.viewport.y) * 2.0);
  var out: VsOut;
  out.pos = vec4<f32>(ndc, 0.0, 1.0);
  out.uv = mix(g.uv.xy, g.uv.zw, corner);
  out.screen_pos = pos;
  out.idx = iid;
  return out;
}
@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let g = glyphs[in.idx];
  if (g.clip_w >= 0.0 && g.clip_h >= 0.0) {
    if (in.screen_pos.x < g.clip_x || in.screen_pos.y < g.clip_y ||
        in.screen_pos.x > g.clip_x + g.clip_w || in.screen_pos.y > g.clip_y + g.clip_h) {
      discard;
    }
  }
  let tex = textureSample(atlas_tex, atlas_samp, in.uv);
  if (g.is_color != 0u) {
    if (tex.a <= 0.001) { discard; }
    return vec4<f32>(tex.rgb * tex.a, tex.a);
  }
  let col = unpack_rgba(g.color_rgba);
  let a = col.a * pow(clamp(tex.a, 0.0, 1.0), 1.45);
  if (a <= 0.001) { discard; }
  return vec4<f32>(col.rgb * a, a);
}
