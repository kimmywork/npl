struct Uniforms {
  viewport: vec2<f32>,
  scale: f32,
  pad: f32,
};
struct Quad {
  bounds: vec4<f32>,
  radii: vec4<f32>,
  colors: vec4<u32>,
  params: vec4<f32>,
  clip: vec4<f32>,
  corner: vec4<u32>, /* x: 0 = circular arc, 1 = continuous/squircle */
};
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> quads: array<Quad>;
struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) local_pos: vec2<f32>,
  @location(1) screen_pos: vec2<f32>,
  @location(2) @interpolate(flat) idx: u32,
};
@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VsOut {
  let q = quads[iid];
  let blur = q.params.y;
  let pad = blur * 2.0 + max(abs(q.params.z), abs(q.params.w)) + 2.0;
  var uv = vec2<f32>(0.0, 0.0);
  switch (vid) {
    case 0u: { uv = vec2<f32>(0.0, 0.0); }
    case 1u: { uv = vec2<f32>(1.0, 0.0); }
    case 2u: { uv = vec2<f32>(0.0, 1.0); }
    case 3u: { uv = vec2<f32>(1.0, 0.0); }
    case 4u: { uv = vec2<f32>(1.0, 1.0); }
    default: { uv = vec2<f32>(0.0, 1.0); }
  }
  let ext_pos = q.bounds.xy - vec2<f32>(pad, pad) + uv * (q.bounds.zw + vec2<f32>(pad * 2.0, pad * 2.0));
  let ndc = vec2<f32>((ext_pos.x / u.viewport.x) * 2.0 - 1.0, 1.0 - (ext_pos.y / u.viewport.y) * 2.0);
  var out: VsOut;
  out.pos = vec4<f32>(ndc, 0.0, 1.0);
  out.local_pos = ext_pos - q.bounds.xy;
  out.screen_pos = ext_pos;
  out.idx = iid;
  return out;
}
@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let q = quads[in.idx];
  if (q.clip.z >= 0.0 && q.clip.w >= 0.0) {
    if (in.screen_pos.x < q.clip.x || in.screen_pos.y < q.clip.y ||
        in.screen_pos.x > q.clip.x + q.clip.z || in.screen_pos.y > q.clip.y + q.clip.w) {
      discard;
    }
  }
  let half_size = q.bounds.zw * 0.5;
  let p = in.local_pos - half_size;
  let continuous = q.corner.x != 0u;
  let dist = sd_box_style(p, half_size, q.radii, continuous);
  let aa = max(0.5 / max(u.scale, 1.0), 0.5);
  let fill_cov = 1.0 - smoothstep(-aa, aa, dist);
  var c1 = unpack_rgba(q.colors.x);
  if (q.colors.y != 0u) {
    let c2 = unpack_rgba(q.colors.y);
    let t = clamp(in.local_pos.y / max(q.bounds.w, 1.0), 0.0, 1.0);
    c1 = mix(c1, c2, t);
  }
  var out_col = vec4<f32>(0.0, 0.0, 0.0, 0.0);
  let blur = q.params.y;
  if (blur > 0.0 && q.colors.w != 0u) {
    let sp = p - vec2<f32>(q.params.z, q.params.w);
    let sdist = sd_box_style(sp, half_size, q.radii, continuous);
    let scov = 1.0 - smoothstep(-blur, blur, sdist);
    let scol = unpack_rgba(q.colors.w);
    out_col = vec4<f32>(scol.rgb, scol.a * scov);
  }
  var body_col = c1;
  let bw = q.params.x;
  if (bw > 0.0 && q.colors.z != 0u) {
    let bcol = unpack_rgba(q.colors.z);
    let border_t = smoothstep(-bw - aa, -bw + aa, dist);
    body_col = mix(body_col, bcol, border_t * bcol.a);
  }
  let fg = vec4<f32>(body_col.rgb, body_col.a * fill_cov);
  let a_out = fg.a + out_col.a * (1.0 - fg.a);
  if (a_out <= 0.0001) { discard; }
  let rgb_out = (fg.rgb * fg.a + out_col.rgb * out_col.a * (1.0 - fg.a)) / a_out;
  return vec4<f32>(rgb_out * a_out, a_out);
}
