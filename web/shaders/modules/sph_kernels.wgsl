// 2D SPH kernels and the Tait equation of state, mirroring src/core/sph_core.nim.

const SPH_KERNEL_PI: f32 = 3.141592653589793;

// 2D poly6 kernel W(r, h) = 4/(pi h^8) * (h^2 - r^2)^3, 0 for r >= h. Müller,
// Charypar & Gross 2003: https://matthias-research.github.io/pages/publications/sca03.pdf
fn sphPoly6Weight2d(distance: f32, smoothingRadius: f32) -> f32 {
  if (distance >= smoothingRadius) {
    return 0.0;
  }
  let normalization = 4.0 / (SPH_KERNEL_PI * pow(smoothingRadius, 8.0));
  let radiusSq = smoothingRadius * smoothingRadius;
  let diff = radiusSq - distance * distance;
  return normalization * diff * diff * diff;
}

// Magnitude of the 2D spiky kernel's radial gradient, |dW/dr| = 30/(pi h^5) *
// (h - r)^2, 0 for r >= h. Non-negative: the caller multiplies a unit
// direction. Same source as poly6.
fn sphSpikyGradientMagnitude2d(distance: f32, smoothingRadius: f32) -> f32 {
  if (distance >= smoothingRadius) {
    return 0.0;
  }
  let normalization = 30.0 / (SPH_KERNEL_PI * pow(smoothingRadius, 5.0));
  let diff = smoothingRadius - distance;
  return normalization * diff * diff;
}

// Tait equation of state: P = stiffness * ((density/restDensity)^gamma - 1).
// Callers keep density > 0 (the pow base must be non-negative). Monaghan 1994:
// https://ui.adsabs.harvard.edu/abs/1994JCoPh.110..399M/abstract
fn sphTaitPressure(density: f32, restDensity: f32, stiffness: f32, gamma: f32) -> f32 {
  return stiffness * (pow(density / restDensity, gamma) - 1.0);
}
