// The toroidal camera, in the shader — mirrored by hand against src/core/camera_core.nim.

//! import camera

// Mirrors camera_core.nearestImageDelta (physics_core.wrapDelta with halfSize =
// size/2). This hides the seam: a particle at x=1 with the camera near
// x=worldWidth is two units away across the wrap, and the long-way offset would
// draw a hard cut at the world edge.
fn cameraNearestDelta(position: f32, center: f32, size: f32) -> f32 {
  let delta = position - center;
  let halfSize = size * 0.5;
  if (delta > halfSize) {
    return delta - size;
  }
  if (delta < -halfSize) {
    return delta + size;
  }
  return delta;
}

// Mirrors camera_core.toClip: returns the unflipped normalized position; the
// call site flips y.
fn cameraToClip(worldPos: vec2f, cam: Camera, worldSize: vec2f) -> vec2f {
  let delta = vec2f(
    cameraNearestDelta(worldPos.x, cam.centerX, worldSize.x),
    cameraNearestDelta(worldPos.y, cam.centerY, worldSize.y));
  return delta * 2.0 * cam.zoom / worldSize;
}

// No wrapping. Quad corners go through this, not cameraToClip: the particle
// picks its image once, or a quad near the half-world line would wrap some
// corners and not others and tear across the screen.
fn cameraOffsetToClip(offset: vec2f, cam: Camera, worldSize: vec2f) -> vec2f {
  return offset * 2.0 * cam.zoom / worldSize;
}

// Inverse of the vertex path. Screen UV and world both have (0,0) at the
// top-left, so neither axis flips: the renderer's y flip and the UV y flip
// cancel.
fn cameraScreenUvToWorld(uv: vec2f, cam: Camera, worldSize: vec2f) -> vec2f {
  return vec2f(cam.centerX, cam.centerY) +
    (uv * 2.0 - 1.0) * worldSize / (2.0 * cam.zoom);
}

fn cameraWorldToScreenUv(world: vec2f, cam: Camera, worldSize: vec2f) -> vec2f {
  return (world - vec2f(cam.centerX, cam.centerY)) * cam.zoom / worldSize + 0.5;
}

// Sampling wraps because both samplers use repeat addressing, so a view
// straddling the world edge reads both sides.
fn cameraScreenUvToFieldUv(uv: vec2f, cam: Camera, worldSize: vec2f) -> vec2f {
  return cameraScreenUvToWorld(uv, cam, worldSize) / worldSize;
}
