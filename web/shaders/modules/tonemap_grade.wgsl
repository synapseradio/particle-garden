// HDR light to display color: exposure, ACES tonemap, then the saturation,
// contrast and temperature grade.

//! import tonemap_params

fn luminance(color: vec3f) -> f32 {
  return dot(color, vec3f(0.2126, 0.7152, 0.0722));
}

// Narkowicz ACES filmic fit; maps unbounded HDR into [0,1].
// https://knarkowicz.wordpress.com/2016/01/06/aces-filmic-tone-mapping-curve
fn acesFilmic(hdr: vec3f) -> vec3f {
  let a = 2.51;
  let b = 0.03;
  let c = 2.43;
  let d = 0.59;
  let e = 0.14;
  return clamp((hdr * (a * hdr + b)) / (hdr * (c * hdr + d) + e),
               vec3f(0.0), vec3f(1.0));
}

// Positive temperature warms.
fn tonemapGrade(light: vec3f, params: TonemapParams) -> vec3f {
  let hdr = light * params.exposure;
  var color = acesFilmic(hdr);

  let lum = luminance(color);
  color = mix(vec3f(lum), color, params.saturation);

  color = (color - 0.5) * params.contrast + 0.5;

  color = color * vec3f(1.0 + params.temperature * 0.1, 1.0,
                        1.0 - params.temperature * 0.1);

  return clamp(color, vec3f(0.0), vec3f(1.0));
}
