---
group: bloom
---

# Bloom & Grade

Above zero Bloom Intensity, the glow renders in high dynamic range, blurs,
and passes through a color grade before reaching the screen. The four grade
sliders act inside that path, so each is dormant while Bloom Intensity sits
at zero.

- `bloomIntensity` — the bloom strength: how much of the blurred glow folds
  back into the image. It starts at zero, which turns bloom off; ride it up
  to swell the glow. The bloom toggle on a controller switches between zero
  and the last strength above zero.
  Interacts with: Intensity and the glow sliders (what it blurs).
- `exposure` — the overall brightness of the graded image.
  Interacts with: Saturation, Contrast, Temperature (applied after it).
- `saturation` — how vivid the colors stay through the grade.
  Interacts with: Exposure (before it); Palette Saturation.
- `contrast` — how hard the grade separates dark from light.
  Interacts with: Exposure and Saturation (before it).
- `temperature` — tilts the grade between cool and warm.
  Interacts with: Warmth.
