# src/core/memory_layout.nim: buffer offsets are aligned, do not overlap and
# fit the allocation; the alignment helper rounds up to a multiple of 4.

import std/unittest
import ../src/core/memory_layout

const MEMORY_LAYOUT_TESTS_LOADED* = true

suite "Memory Layout Alignment":
  test "particle buffer is 4-byte aligned":
    check OFFSETS.particlesA mod 4 == 0

  test "matrix is 4-byte aligned":
    check OFFSETS.matrix mod 4 == 0

suite "Memory Layout No Overlap":
  const PARTICLE_BUFFER_SIZE = MAX_PARTICLES * PARTICLE_STRIDE

  test "matrix starts after particlesA":
    check OFFSETS.matrix >= OFFSETS.particlesA + PARTICLE_BUFFER_SIZE

suite "Memory Layout Size Constraints":
  test "total size fits in allocated memory":
    let allocatedBytes = WASM_MEMORY_PAGES * 65536
    check OFFSETS.totalSize <= allocatedBytes

  test "total size is reasonable":
    check OFFSETS.totalSize < 64 * 1024 * 1024

  test "data starts at WASM_DATA_OFFSET":
    check OFFSETS.particlesA == WASM_DATA_OFFSET

suite "Alignment Helper":
  # align4 places every buffer offset; an off-by-one here silently misaligns a
  # TypedArray view and corrupts reads. These pin the rounding contract directly.
  test "align4 returns the input unchanged when it is already a multiple of 4":
    check align4(0) == 0
    check align4(4) == 4
    check align4(8) == 8
    check align4(4096) == 4096

  test "align4 rounds up to the next multiple of 4 when the input is unaligned":
    check align4(1) == 4
    check align4(2) == 4
    check align4(3) == 4
    check align4(5) == 8
    check align4(7) == 8
    check align4(4095) == 4096
