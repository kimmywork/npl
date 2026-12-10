// Triangle mesh path pipeline: CPU-tessellated fill/stroke vertices with a
// per-vertex coverage ramp for antialiased edges.
struct Uniforms {
  viewport: vec2<f32>,
  scale: f32,
  pad: f32,
};
@group(0) @binding(0) var<uniform> u: Uniforms;

struct VsIn {
  @location(0) pos: vec2<f32>,
  @location(1) coverage: f32,
  @location(2) color: u32,
  @location(3) clip: vec4<f32>,
};

struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) coverage: f32,
  @location(1) color: vec4<f32>,
  @location(2) screen_pos: vec2<f32>,
  @location(3) clip: vec4<f32>,
};

@vertex fn vs_main(in: VsIn) -> VsOut {
  let ndc = vec2<f32>((in.pos.x / u.viewport.x) * 2.0 - 1.0,
                      1.0 - (in.pos.y / u.viewport.y) * 2.0);
  var out: VsOut;
  out.pos = vec4<f32>(ndc, 0.0, 1.0);
  out.coverage = in.coverage;
  out.color = unpack_rgba(in.color);
  out.screen_pos = in.pos;
  out.clip = in.clip;
  return out;
}

@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  if (in.clip.w >= 0.0) {
    if (in.screen_pos.x < in.clip.x || in.screen_pos.y < in.clip.y ||
        in.screen_pos.x > in.clip.x + in.clip.z ||
        in.screen_pos.y > in.clip.y + in.clip.w) {
      discard;
    }
  }
  let a = in.color.a * clamp(in.coverage, 0.0, 1.0);
  if (a <= 0.002) { discard; }
  return vec4<f32>(in.color.rgb * a, a);
}
