// LiquidGlass overlay: samples the Kawase-blurred backdrop, bends the UVs
// along the rounded-rect SDF gradient, adds chromatic dispersion, glass tint,
// a fresnel rim highlight and ordered dithering.
struct Uniforms {
  viewport: vec2<f32>,
  scale: f32,
  pad: f32,
};
struct Glass {
  rect: vec4<f32>,
  radii: vec4<f32>,
  tint: vec4<f32>,
  rim: vec4<f32>,
  params: vec4<f32>, /* edge_width, strength, dispersion, dither */
  clip: vec4<f32>,
  corner: vec4<u32>, /* x: 0 = circular arc, 1 = continuous/squircle */
};
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> glasses: array<Glass>;
@group(0) @binding(2) var backdrop: texture_2d<f32>;
@group(0) @binding(3) var backdrop_samp: sampler;

struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) screen_pos: vec2<f32>,
  @location(1) idx: u32,
};

@vertex fn vs_main(@builtin(vertex_index) vid: u32,
                   @builtin(instance_index) iid: u32) -> VsOut {
  let g = glasses[iid];
  var uv = vec2<f32>(0.0, 0.0);
  switch (vid) {
    case 0u: { uv = vec2<f32>(0.0, 0.0); }
    case 1u: { uv = vec2<f32>(1.0, 0.0); }
    case 2u: { uv = vec2<f32>(0.0, 1.0); }
    case 3u: { uv = vec2<f32>(1.0, 0.0); }
    case 4u: { uv = vec2<f32>(1.0, 1.0); }
    default: { uv = vec2<f32>(0.0, 1.0); }
  }
  let pad = 2.0;
  let ext = g.rect.xy - vec2<f32>(pad, pad) +
            uv * (g.rect.zw + vec2<f32>(pad * 2.0, pad * 2.0));
  let ndc = vec2<f32>((ext.x / u.viewport.x) * 2.0 - 1.0,
                      1.0 - (ext.y / u.viewport.y) * 2.0);
  var out: VsOut;
  out.pos = vec4<f32>(ndc, 0.0, 1.0);
  out.screen_pos = ext;
  out.idx = iid;
  return out;
}

fn hash21(p: vec2<f32>) -> f32 {
  return fract(sin(dot(p, vec2<f32>(12.9898, 78.233))) * 43758.5453);
}

@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let g = glasses[in.idx];
  if (g.clip.w >= 0.0) {
    if (in.screen_pos.x < g.clip.x || in.screen_pos.y < g.clip.y ||
        in.screen_pos.x > g.clip.x + g.clip.z ||
        in.screen_pos.y > g.clip.y + g.clip.w) {
      discard;
    }
  }
  let half_size = g.rect.zw * 0.5;
  let local = in.screen_pos - g.rect.xy - half_size;
  let sd = sd_box_style(local, half_size, g.radii, g.corner.x != 0u);
  let aa = max(0.5 / max(u.scale, 1.0), 0.5);
  let cov = 1.0 - smoothstep(-aa, aa, sd);
  if (cov <= 0.001) { discard; }

  let edge_w = max(g.params.x, 0.5);
  let edge = 1.0 - smoothstep(0.0, edge_w, -sd);
  let n = normalize(vec2<f32>(dpdx(sd), dpdy(sd)) + vec2<f32>(1e-5, 1e-5));
  let strength = g.params.y;
  let disp = n * (edge * edge) * strength * 36.0;
  let uv = in.screen_pos / u.viewport;
  let uv_r = (in.screen_pos + disp * (1.0 + g.params.z * 0.08)) / u.viewport;
  let uv_g = (in.screen_pos + disp) / u.viewport;
  let uv_b = (in.screen_pos + disp * (1.0 - g.params.z * 0.08)) / u.viewport;
  let br = textureSampleLevel(backdrop, backdrop_samp, uv_r, 0.0).r;
  let bg = textureSampleLevel(backdrop, backdrop_samp, uv_g, 0.0).g;
  let bb = textureSampleLevel(backdrop, backdrop_samp, uv_b, 0.0).b;
  var col = vec3<f32>(br, bg, bb);
  let base = textureSampleLevel(backdrop, backdrop_samp, uv, 0.0);
  col = mix(col, base.rgb, 0.35);
  col = mix(col, g.tint.rgb, g.tint.a);
  let rim = pow(edge, 2.5) * g.rim.a;
  col = col + g.rim.rgb * rim;
  let dither = (hash21(in.screen_pos * max(u.scale, 1.0)) - 0.5) *
               g.params.w / 255.0;
  col = clamp(col + vec3<f32>(dither), vec3<f32>(0.0), vec3<f32>(1.0));
  let alpha = clamp(0.72 + g.tint.a * 0.28 + rim * 0.3, 0.0, 1.0) * cov;
  if (alpha <= 0.002) { discard; }
  return vec4<f32>(col * alpha, alpha);
}
