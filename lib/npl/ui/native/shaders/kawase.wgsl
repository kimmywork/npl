// Kawase dual-filter blur pass: mode 0 downsamples with 4 diagonal taps,
// mode 1 upsamples with 8 taps.  One fullscreen triangle covers the target.
struct Params {
  texel: vec2<f32>,
  mode: f32,
  pad: f32,
};
@group(0) @binding(0) var<uniform> p: Params;
@group(0) @binding(1) var src: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;

struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
};

@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pnts = array<vec2<f32>, 3>(
    vec2<f32>(-1.0, -1.0),
    vec2<f32>(3.0, -1.0),
    vec2<f32>(-1.0, 3.0)
  );
  let xy = pnts[vid];
  var out: VsOut;
  out.pos = vec4<f32>(xy, 0.0, 1.0);
  out.uv = vec2<f32>((xy.x + 1.0) * 0.5, (1.0 - xy.y) * 0.5);
  return out;
}

@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let o = p.texel;
  let down = (
    textureSampleLevel(src, samp, in.uv + vec2<f32>(-o.x, -o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(o.x, -o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(-o.x, o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(o.x, o.y), 0.0)
  ) * 0.25;
  let up = (
    textureSampleLevel(src, samp, in.uv + vec2<f32>(-2.0 * o.x, 0.0), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(2.0 * o.x, 0.0), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(0.0, -2.0 * o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(0.0, 2.0 * o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(-o.x, -o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(o.x, -o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(-o.x, o.y), 0.0) +
    textureSampleLevel(src, samp, in.uv + vec2<f32>(o.x, o.y), 0.0)
  ) * 0.125;
  return select(down, up, p.mode > 0.5);
}
