// Shared WGSL helpers for all npl-ui pipelines.
fn unpack_rgba(c: u32) -> vec4<f32> {
  return vec4<f32>(
    f32((c >> 24u) & 255u) / 255.0,
    f32((c >> 16u) & 255u) / 255.0,
    f32((c >> 8u) & 255u) / 255.0,
    f32(c & 255u) / 255.0
  );
}

fn srgb_to_linear(c: vec3<f32>) -> vec3<f32> {
  let lo = c / 12.92;
  let hi = pow((c + vec3<f32>(0.055)) / 1.055, vec3<f32>(2.4));
  return select(hi, lo, c <= vec3<f32>(0.04045));
}

fn erf_approx(x: f32) -> f32 {
  let s = sign(x);
  let a = abs(x);
  let t = 1.0 / (1.0 + 0.3275911 * a);
  let y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);
  return s * y;
}

fn sd_rounded_box(p: vec2<f32>, half_size: vec2<f32>, radii: vec4<f32>) -> f32 {
  let r_pair = select(radii.xw, radii.yz, p.x > 0.0);
  let r = select(r_pair.x, r_pair.y, p.y > 0.0);
  let clamped_r = min(r, min(half_size.x, half_size.y));
  let q = abs(p) - half_size + vec2<f32>(clamped_r, clamped_r);
  return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0, 0.0))) - clamped_r;
}

/* Apple-style continuous corner (squircle).  Uses an n=4 superellipse for
 * the corner lobe while keeping the straight edges of a rounded box.  The
 * distance is approximate but stable enough for the 1px AA band. */
fn sd_continuous_box(p: vec2<f32>, half_size: vec2<f32>, radii: vec4<f32>) -> f32 {
  let r_pair = select(radii.xw, radii.yz, p.x > 0.0);
  let r = select(r_pair.x, r_pair.y, p.y > 0.0);
  let clamped_r = min(r, min(half_size.x, half_size.y));
  let q = abs(p) - half_size + vec2<f32>(clamped_r, clamped_r);
  let qp = max(q, vec2<f32>(0.0, 0.0));
  let lobe = pow(pow(qp.x, 4.0) + pow(qp.y, 4.0), 0.25);
  return min(max(q.x, q.y), 0.0) + lobe - clamped_r;
}

fn sd_box_style(p: vec2<f32>, half_size: vec2<f32>, radii: vec4<f32>,
                continuous: bool) -> f32 {
  if (continuous) {
    return sd_continuous_box(p, half_size, radii);
  }
  return sd_rounded_box(p, half_size, radii);
}
