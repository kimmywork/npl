// SDF vector icon pipeline.  Coordinates are normalized to the icon box
// (roughly [-1, 1]); stroke widths arrive in logical pixels.
struct Uniforms {
  viewport: vec2<f32>,
  scale: f32,
  pad: f32,
};
struct Icon {
  bounds: vec4<f32>,
  color_rgba: u32,
  icon_id: u32,
  stroke: f32,
  pad: f32,
  clip: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> icons: array<Icon>;
struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) local: vec2<f32>,
  @location(1) screen_pos: vec2<f32>,
  @location(2) @interpolate(flat) idx: u32,
};
@vertex fn vs_main(@builtin(vertex_index) vid: u32,
                   @builtin(instance_index) iid: u32) -> VsOut {
  let ic = icons[iid];
  var corner = vec2<f32>(0.0, 0.0);
  switch (vid) {
    case 0u: { corner = vec2<f32>(0.0, 0.0); }
    case 1u: { corner = vec2<f32>(1.0, 0.0); }
    case 2u: { corner = vec2<f32>(0.0, 1.0); }
    case 3u: { corner = vec2<f32>(1.0, 0.0); }
    case 4u: { corner = vec2<f32>(1.0, 1.0); }
    default: { corner = vec2<f32>(0.0, 1.0); }
  }
  let local = corner * ic.bounds.zw;
  let pos = ic.bounds.xy + local;
  let ndc = vec2<f32>((pos.x / u.viewport.x) * 2.0 - 1.0,
                      1.0 - (pos.y / u.viewport.y) * 2.0);
  var out: VsOut;
  out.pos = vec4<f32>(ndc, 0.0, 1.0);
  out.local = local;
  out.screen_pos = pos;
  out.idx = iid;
  return out;
}

fn sd_seg(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
  let pa = p - a;
  let ba = b - a;
  let h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
  return length(pa - ba * h);
}
fn sd_box(p: vec2<f32>, h: vec2<f32>) -> f32 {
  let d = abs(p) - h;
  return length(max(d, vec2<f32>(0.0))) + min(max(d.x, d.y), 0.0);
}
fn sd_circle(p: vec2<f32>, r: f32) -> f32 { return length(p) - r; }
fn poly2(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, s: f32) -> f32 {
  return sd_seg(p, a, b) - s;
}
fn poly3(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, c: vec2<f32>, s: f32) -> f32 {
  return min(sd_seg(p, a, b), sd_seg(p, b, c)) - s;
}
fn poly4(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, c: vec2<f32>, d: vec2<f32>,
         s: f32) -> f32 {
  return min(min(sd_seg(p, a, b), sd_seg(p, b, c)), sd_seg(p, c, d)) - s;
}
fn ring(p: vec2<f32>, r: f32, s: f32) -> f32 { return abs(sd_circle(p, r)) - s; }
fn min3(a: f32, b: f32, c: f32) -> f32 { return min(min(a, b), c); }
fn min4(a: f32, b: f32, c: f32, d: f32) -> f32 { return min(min(a, b), min(c, d)); }
fn triangle(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, c: vec2<f32>, s: f32)
    -> f32 {
  // Signed distance to the filled triangle; s is ignored (outline done by
  // subtracting/adding in the caller when needed).
  let d0 = dot(p - a, normalize(vec2<f32>(a.y - b.y, b.x - a.x)));
  let d1 = dot(p - b, normalize(vec2<f32>(b.y - c.y, c.x - b.x)));
  let d2 = dot(p - c, normalize(vec2<f32>(c.y - a.y, a.x - c.x)));
  return max(max(d0, d1), d2) - s;
}
fn icon_sdf(id: u32, p: vec2<f32>, s: f32) -> f32 {
  switch (id) {
    case 0u: { return min(poly2(p, vec2<f32>(0.2, 0.5), vec2<f32>(-0.2, 0.0), s),
                          poly2(p, vec2<f32>(-0.2, 0.0), vec2<f32>(0.2, -0.5), s)); }
    case 1u: { return min(poly2(p, vec2<f32>(-0.2, 0.5), vec2<f32>(0.2, 0.0), s),
                          poly2(p, vec2<f32>(0.2, 0.0), vec2<f32>(-0.2, -0.5), s)); }
    case 2u: { return min(poly2(p, vec2<f32>(-0.5, 0.2), vec2<f32>(0.0, -0.25), s),
                          poly2(p, vec2<f32>(0.0, -0.25), vec2<f32>(0.5, 0.2), s)); }
    case 3u: { return min(poly2(p, vec2<f32>(-0.5, -0.2), vec2<f32>(0.0, 0.25), s),
                          poly2(p, vec2<f32>(0.0, 0.25), vec2<f32>(0.5, -0.2), s)); }
    case 4u: { return min4(poly2(p, vec2<f32>(-0.45, 0.25), vec2<f32>(0.0, -0.05), s),
                           poly2(p, vec2<f32>(0.0, -0.05), vec2<f32>(0.45, 0.25), s),
                           poly2(p, vec2<f32>(-0.45, -0.25), vec2<f32>(0.0, 0.05), s),
                           poly2(p, vec2<f32>(0.0, 0.05), vec2<f32>(0.45, -0.25), s)); }
    case 5u: { return poly3(p, vec2<f32>(-0.55, -0.1), vec2<f32>(-0.15, 0.4),
                               vec2<f32>(0.55, -0.45), s); }
    case 6u: { return poly2(p, vec2<f32>(-0.5, 0.0), vec2<f32>(0.5, 0.0), s); }
    case 7u: { return min(poly2(p, vec2<f32>(-0.5, 0.0), vec2<f32>(0.5, 0.0), s),
                          poly2(p, vec2<f32>(0.0, -0.5), vec2<f32>(0.0, 0.5), s)); }
    case 8u: { return min(poly2(p, vec2<f32>(-0.45, -0.45), vec2<f32>(0.45, 0.45), s),
                          poly2(p, vec2<f32>(0.45, -0.45), vec2<f32>(-0.45, 0.45), s)); }
    case 9u: { return min(ring(p - vec2<f32>(-0.05, -0.05), 0.45, s),
                          poly2(p, vec2<f32>(0.3, 0.3), vec2<f32>(0.65, 0.65), s)); }
    case 10u: { return min3(
                           min(poly2(p, vec2<f32>(-0.6, 0.4), vec2<f32>(0.6, 0.4), s),
                               ring(p - vec2<f32>(-0.25, 0.4), 0.16, s)),
                           min(poly2(p, vec2<f32>(-0.6, 0.0), vec2<f32>(0.6, 0.0), s),
                               ring(p - vec2<f32>(0.25, 0.0), 0.16, s)),
                           min(poly2(p, vec2<f32>(-0.6, -0.4), vec2<f32>(0.6, -0.4), s),
                               ring(p - vec2<f32>(-0.1, -0.4), 0.16, s))); }
    case 11u: { return min(abs(sd_box(p + vec2<f32>(0.0, 0.08), vec2<f32>(0.55, 0.42))) - s,
                            poly2(p, vec2<f32>(-0.55, -0.34), vec2<f32>(-0.2, -0.34), s)); }
    case 12u: { return min4(abs(sd_box(p + vec2<f32>(0.0, 0.08), vec2<f32>(0.55, 0.42))) - s,
                             poly2(p, vec2<f32>(-0.55, -0.34), vec2<f32>(-0.2, -0.34), s),
                             poly2(p, vec2<f32>(-0.55, -0.34), vec2<f32>(-0.35, -0.55), s),
                             poly2(p, vec2<f32>(-0.35, -0.55), vec2<f32>(0.3, -0.55), s)); }
    case 13u: { return min3(abs(sd_box(p + vec2<f32>(0.0, 0.05), vec2<f32>(0.4, 0.5))) - s,
                            poly2(p, vec2<f32>(0.05, -0.45), vec2<f32>(0.4, -0.1), s),
                            poly2(p, vec2<f32>(0.05, -0.45), vec2<f32>(0.05, -0.1), s)); }
    case 14u: { return min3(abs(sd_box(p + vec2<f32>(0.0, 0.05), vec2<f32>(0.4, 0.5))) - s,
                            poly2(p, vec2<f32>(0.05, -0.45), vec2<f32>(0.4, -0.1), s),
                            min(poly2(p, vec2<f32>(0.0, -0.35), vec2<f32>(0.0, 0.05), s),
                                poly2(p, vec2<f32>(-0.2, -0.15), vec2<f32>(0.2, -0.15), s))); }
    case 15u: { return min3(ring(p, 0.28, s),
                            min(poly2(p, vec2<f32>(0.0, 0.55), vec2<f32>(0.0, 0.8), s),
                                poly2(p, vec2<f32>(0.0, -0.55), vec2<f32>(0.0, -0.8), s)),
                            min(poly2(p, vec2<f32>(0.55, 0.0), vec2<f32>(0.8, 0.0), s),
                                poly2(p, vec2<f32>(-0.55, 0.0), vec2<f32>(-0.8, 0.0), s))); }
    case 16u: { return max(sd_circle(p + vec2<f32>(0.1, 0.1), 0.55),
                           -sd_circle(p + vec2<f32>(0.35, 0.25), 0.5)) + s; }
    case 17u: { return min3(poly3(p, vec2<f32>(0.55, 0.25), vec2<f32>(-0.45, 0.25),
                                     vec2<f32>(-0.45, -0.35), s),
                            poly2(p, vec2<f32>(-0.45, -0.35), vec2<f32>(-0.75, -0.05), s),
                            poly2(p, vec2<f32>(-0.45, -0.35), vec2<f32>(-0.15, -0.05), s)); }
    case 18u: { return min3(poly3(p, vec2<f32>(-0.55, 0.25), vec2<f32>(0.45, 0.25),
                                     vec2<f32>(0.45, -0.35), s),
                            poly2(p, vec2<f32>(0.45, -0.35), vec2<f32>(0.75, -0.05), s),
                            poly2(p, vec2<f32>(0.45, -0.35), vec2<f32>(0.15, -0.05), s)); }
    case 19u: { return min4(abs(sd_box(p, vec2<f32>(0.55, 0.55))) - s,
                            poly2(p, vec2<f32>(-0.25, -0.55), vec2<f32>(-0.25, -0.15), s),
                            poly3(p, vec2<f32>(-0.25, -0.15), vec2<f32>(0.2, -0.15),
                                  vec2<f32>(0.2, -0.55), s),
                            abs(sd_box(p + vec2<f32>(0.0, 0.25), vec2<f32>(0.3, 0.2))) - s); }
    case 20u: { return min3(ring(p, 0.55, s),
                            ring(p + vec2<f32>(0.0, 0.22), 0.04, 0.04),
                            poly2(p, vec2<f32>(0.0, 0.05), vec2<f32>(0.0, -0.3), s)); }
    case 21u: { return min3(abs(triangle(p, vec2<f32>(0.0, -0.55), vec2<f32>(-0.62, 0.55),
                                             vec2<f32>(0.62, 0.55), s)) - s,
                            poly2(p, vec2<f32>(0.0, 0.08), vec2<f32>(0.0, 0.3), s),
                            ring(p + vec2<f32>(0.0, -0.12), 0.045, 0.045)); }
    case 22u: { return min3(ring(p, 0.55, s),
                            poly2(p, vec2<f32>(0.0, 0.0), vec2<f32>(0.0, 0.3), s),
                            ring(p + vec2<f32>(0.0, -0.25), 0.045, 0.045)); }
    default: { return min(ring(p, 0.55, s),
                          poly3(p, vec2<f32>(-0.32, 0.0), vec2<f32>(-0.08, -0.28),
                                vec2<f32>(0.35, 0.3), s)); }
  }
}

@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let ic = icons[in.idx];
  if (ic.clip.z >= 0.0 && ic.clip.w >= 0.0) {
    if (in.screen_pos.x < ic.clip.x || in.screen_pos.y < ic.clip.y ||
        in.screen_pos.x > ic.clip.x + ic.clip.z ||
        in.screen_pos.y > ic.clip.y + ic.clip.w) {
      discard;
    }
  }
  let half = ic.bounds.zw * 0.5;
  let scale = max(min(half.x, half.y), 1.0);
  let p = (in.local - half) / scale;
  let px = max(u.scale, 1.0) * scale;
  let s = max(ic.stroke * 0.5 / px, 0.5 / px);
  let d = icon_sdf(ic.icon_id, p, s);
  let aa = max(fwidth(d) * 0.5, 0.5 / px);
  let cov = 1.0 - smoothstep(-aa, aa, d);
  let c = unpack_rgba(ic.color_rgba);
  let a = c.a * cov;
  if (a <= 0.001) { discard; }
  return vec4<f32>(c.rgb * a, a);
}
