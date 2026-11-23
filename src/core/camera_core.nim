# render.wgsl and glow.wgsl mirror toClip; the pair is hand-maintained with no
# compile-time link, the same contract grayScottStep and rd-step.wgsl have.

import std/math
import physics_core

const
  CAMERA_DEFAULT_ZOOM* = 1.0'f32
    ## The view that reproduces the pre-camera framing: the whole world once, centred.
  DENSITY_SIZE_FLOOR* = 0.7'f32
    ## render.wgsl receives it as MIN_SIZE_MULTIPLIER through shader_config
    ## substitution, so the shader and the visibility math read one number.

func visibleRadiusPx*(sizeParam, sizeMultiplier, zoom: float32): float32 =
  ## The composed on-screen radius in pixels. Mirrors render.wgsl's chain: the
  ## resolution and world factors cancel, so the product is halfSize * zoom, with
  ## baseSize = sizeParam + 1 as the renderer writes it.
  (sizeParam + 1.0'f32) * sizeMultiplier * 0.5'f32 * zoom

type
  Camera* = object
    ## centerX/centerY are wrapped into [0, worldSize), held by every constructor
    ## and mover here. The nearest-image maths depends on it: the camera-to-
    ## particle difference then cannot exceed one span, the range
    ## physics_core.wrapDelta's single-step correction covers.
    centerX*: float32
    centerY*: float32
    zoom*: float32

func clampZoom*(zoom, minZoom, maxZoom: float32): float32 =
  ## The bounds arrive as parameters because config_ranges.nim is the single
  ## source of every user-facing range.
  clamp(zoom, minZoom, maxZoom)

func initCamera*(worldWidth, worldHeight: float32): Camera =
  ## At this camera toClip reduces to `(worldPos / worldSize) * 2 - 1`.
  Camera(
    centerX: worldWidth * 0.5'f32,
    centerY: worldHeight * 0.5'f32,
    zoom: CAMERA_DEFAULT_ZOOM)

func nearestImageDelta*(position, center, size: float32): float32 =
  ## A particle at x=1 with the camera at x=worldWidth-1 is two units away across
  ## the wrap, not worldWidth-2 the long way; the long-way offset produces a hard
  ## cut at the world edge.
  wrapDelta(position - center, size, size * 0.5'f32)

func toClip*(worldX, worldY: float32, camera: Camera,
    worldWidth, worldHeight: float32): tuple[x, y: float32] =
  ## Reduces to `(worldPos / worldSize) * 2 - 1` when the camera is centred with
  ## zoom 1, which lets a camera be added without restating the default view.
  ## The y flip render.wgsl applies stays in the shader; this returns the
  ## unflipped position.
  let deltaX = nearestImageDelta(worldX, camera.centerX, worldWidth)
  let deltaY = nearestImageDelta(worldY, camera.centerY, worldHeight)
  (x: deltaX * 2.0'f32 * camera.zoom / worldWidth,
   y: deltaY * 2.0'f32 * camera.zoom / worldHeight)

# Screen UV (0,0) is the top-left, matching world (0,0), so both axes use
# `uv * 2 - 1` with no extra flip: the renderer's y flip and the UV y flip cancel.

func screenUvToWorld*(uvX, uvY: float32, camera: Camera,
    worldWidth, worldHeight: float32): tuple[x, y: float32] =
  ## At the default camera this is `uv * worldSize`. Mirrors
  ## camera_transform.cameraScreenUvToWorld.
  (x: camera.centerX + (uvX * 2.0'f32 - 1.0'f32) * worldWidth /
     (2.0'f32 * camera.zoom),
   y: camera.centerY + (uvY * 2.0'f32 - 1.0'f32) * worldHeight /
     (2.0'f32 * camera.zoom))

func screenPixelToWorld*(pixelX, pixelY, viewWidthPx, viewHeightPx: float32,
    camera: Camera, worldWidth, worldHeight: float32): tuple[x, y: float32] =
  ## screenUvToWorld with the pixel-to-UV division folded in; the one conversion
  ## every pointer consumer shares, so none can disagree about what the cursor
  ## points at.
  screenUvToWorld(pixelX / viewWidthPx, pixelY / viewHeightPx, camera,
    worldWidth, worldHeight)

func worldToScreenUv*(worldX, worldY: float32, camera: Camera,
    worldWidth, worldHeight: float32): tuple[x, y: float32] =
  ## Deliberately does not take the nearest toroidal image: the fade pass wants
  ## the continuous answer, including values outside [0,1], because the trail
  ## sampler wraps and an image choice would introduce a discontinuity at the
  ## seam. Mirrors camera_transform.cameraWorldToScreenUv.
  (x: (worldX - camera.centerX) * camera.zoom / worldWidth + 0.5'f32,
   y: (worldY - camera.centerY) * camera.zoom / worldHeight + 0.5'f32)

func wrappedCenter(pos, size: float32): float32 =
  ## physics_core.wrapPosition corrects one span, enough for a particle's bounded
  ## step. A camera centre carries no such bound: deltaX and the zoom anchor
  ## arrive from callers, so the fold must hold for any displacement.
  result = pos - floor(pos / size) * size
  # For inputs many spans out the quotient loses enough precision that the fold
  # can land on `size` or a hair below zero. Both mean zero, and the half-open
  # bound is enforced rather than assumed.
  if result < 0.0'f32 or result >= size:
    result = 0.0'f32

func panned*(camera: Camera, deltaX, deltaY: float32,
    worldWidth, worldHeight: float32): Camera =
  ## Rewrapping makes panning by exactly one world width return an identical
  ## view, so nothing accumulates drift and the nearest-image maths keeps its
  ## precondition.
  Camera(
    centerX: wrappedCenter(camera.centerX + deltaX, worldWidth),
    centerY: wrappedCenter(camera.centerY + deltaY, worldHeight),
    zoom: camera.zoom)

func zoomedAt*(camera: Camera, newZoom: float32,
    anchorClipX, anchorClipY: float32,
    worldWidth, worldHeight: float32): Camera =
  ## Keeps the world point under a clip-space anchor under that anchor, which is
  ## what "the wheel zooms at the cursor" means. The anchor's clip position is
  ## `delta * 2 * zoom / size`, so the world offset it names is
  ## `anchorClip * size / (2 * zoom)`; the centre moves by the difference between
  ## the offsets the old and new zoom name.
  let oldOffsetX = anchorClipX * worldWidth / (2.0'f32 * camera.zoom)
  let oldOffsetY = anchorClipY * worldHeight / (2.0'f32 * camera.zoom)
  let newOffsetX = anchorClipX * worldWidth / (2.0'f32 * newZoom)
  let newOffsetY = anchorClipY * worldHeight / (2.0'f32 * newZoom)
  Camera(
    centerX: wrappedCenter(
      camera.centerX + (oldOffsetX - newOffsetX), worldWidth),
    centerY: wrappedCenter(
      camera.centerY + (oldOffsetY - newOffsetY), worldHeight),
    zoom: newZoom)
