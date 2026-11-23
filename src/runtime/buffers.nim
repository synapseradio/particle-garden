# Typed array views over the shared memory that holds particle data, read by
# both CPU and GPU. Particle struct layout: the table in memory_layout.nim.

from std/jsffi import JsObject
import ../bindings/typed_arrays
import ../world/config
import ../core/memory_layout

var wasmMemory*: WebAssemblyMemory
var sharedBuffer*: JsObject

# Particles are 8 f32s (32 bytes) each, matching the WGSL struct for zero-copy
# GPU upload.
var particlesA*: Float32Array

const FLOATS_PER_PARTICLE* = 8

var matrix*: Float32Array

proc allocateBuffers*() =
  wasmMemory = newWebAssemblyMemory(memory_layout.WASM_MEMORY_PAGES, memory_layout.WASM_MEMORY_PAGES_MAX, true)
  sharedBuffer = wasmMemory.buffer

  let layout = MEMORY_LAYOUT

  particlesA = newFloat32Array(sharedBuffer, layout.particlesA, memory_layout.MAX_PARTICLES * FLOATS_PER_PARTICLE)
  matrix = newFloat32Array(sharedBuffer, layout.matrix,
    memory_layout.MAX_SPECIES * memory_layout.MAX_SPECIES)

const
  FIELD_POS_X* = 0
  FIELD_POS_Y* = 1
  FIELD_VEL_X* = 2
  FIELD_VEL_Y* = 3
  FIELD_SPECIES* = 4  # Stored as f32, reinterpret as u32
  FIELD_DENSITY* = 5
  # Fields 6-7 are padding

