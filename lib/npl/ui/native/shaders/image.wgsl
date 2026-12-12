struct Uniforms {
  viewport: vec2<f32>,
  scale: f32,
  pad: f32,
};
struct Image {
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
@group(0) @binding(1) var<storage, read> images: array<Image>;
@group(0) @binding(2) var image_tex: texture_2d<f32>;
@group(0) @binding(3) var image_samp: sampler;

struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
  @location(1) screen_pos: vec2<f32>,
  @location(2) @interpolate(flat) idx: u32,
};

@vertex fn vs_main(@builtin(vertex_index) vid: u32,
                   @builtin(instance_index) iid: u32) -> VsOut {
  let img = images[iid];
  var corner = vec2<f32>(0.0, 0.0);
  switch (vid) {
    case 0u: { corner = vec2<f32>(0.0, 0.0); }
    case 1u: { corner = vec2<f32>(1.0, 0.0); }
    case 2u: { corner = vec2<f32>(0.0, 1.0); }
    case 3u: { corner = vec2<f32>(1.0, 0.0); }
    case 4u: { corner = vec2<f32>(1.0, 1.0); }
    default: { corner = vec2<f32>(0.0, 1.0); }
  }
  let pos = img.bounds.xy + corner * img.bounds.zw;
  let ndc = vec2<f32>((pos.x / u.viewport.x) * 2.0 - 1.0,
                      1.0 - (pos.y / u.viewport.y) * 2.0);
  var out: VsOut;
  out.pos = vec4<f32>(ndc, 0.0, 1.0);
  out.uv = mix(img.uv.xy, img.uv.zw, corner);
  out.screen_pos = pos;
  out.idx = iid;
  return out;
}

@fragment fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let img = images[in.idx];
  if (img.clip_w >= 0.0 && img.clip_h >= 0.0) {
    if (in.screen_pos.x < img.clip_x || in.screen_pos.y < img.clip_y ||
        in.screen_pos.x > img.clip_x + img.clip_w ||
        in.screen_pos.y > img.clip_y + img.clip_h) {
      discard;
    }
  }
  let src = textureSample(image_tex, image_samp, in.uv);
  let tint = unpack_rgba(img.color_rgba);
  let a = src.a * tint.a;
  if (a <= 0.001) { discard; }
  return vec4<f32>(src.rgb * tint.rgb * a, a);
}
