# Everything past computeGridDims is a reference oracle: the grid the simulation
# builds lives in the WGSL bin-count/prefix-sum/bin-scatter passes, which no
# native test can execute. These mirror that arithmetic so the shader math has
# something to be wrong against; nothing in src/ calls them.

import memory_layout

const MAX_GRID* = memory_layout.MAX_GRID

func computeGridDims*(canvasW, canvasH, interactionRadius: int): tuple[
    gridW: int, gridH: int, cellSize: int] =
  ## Cell size tracks the interaction radius so a 3x3 stencil covers all
  ## interactions, floored at 16. Grid dimensions clamp to [1, MAX_GRID].
  let cellSize = max(interactionRadius, 16)

  var gridW = canvasW div cellSize
  var gridH = canvasH div cellSize

  if gridW < 1:
    gridW = 1
  elif gridW > MAX_GRID:
    gridW = MAX_GRID

  if gridH < 1:
    gridH = 1
  elif gridH > MAX_GRID:
    gridH = MAX_GRID

  result = (gridW: gridW, gridH: gridH, cellSize: cellSize)


func computeInverseCellDims*(gridW, gridH: int;
    canvasW, canvasH: float): tuple[invCellW: float, invCellH: float] =
  result = (
    invCellW: float(gridW) / canvasW,
    invCellH: float(gridH) / canvasH
  )


func positionToCellIndex*(px, py: float; gridW, gridH: int;
    invCellW, invCellH: float): int =
  var cx = int(px * invCellW)
  var cy = int(py * invCellH)

  if cx < 0:
    cx = 0
  elif cx >= gridW:
    cx = gridW - 1

  if cy < 0:
    cy = 0
  elif cy >= gridH:
    cy = gridH - 1

  result = cy * gridW + cx


func cellIndexToCoords*(cellIdx, gridW: int): tuple[cx: int, cy: int] =
  result = (cx: cellIdx mod gridW, cy: cellIdx div gridW)


func computePrefixSum*(counts: openArray[int]): seq[int] =
  result = newSeq[int](counts.len)
  var offset = 0
  for idx in 0 ..< counts.len:
    result[idx] = offset
    offset += counts[idx]


func validateGridOffsets*(offsets, counts: openArray[int];
    particleCount: int): bool =
  ## The contiguity check separates a healthy prefix sum from a corrupted
  ## bin-scatter: a gap leaves slots unclaimed and an overlap makes two cells
  ## share slots, and both can pass the per-cell bound and total-count checks.
  if offsets.len != counts.len:
    return false

  var totalCount = 0
  for idx in 0 ..< offsets.len:
    if offsets[idx] < 0:
      return false
    if offsets[idx] + counts[idx] > particleCount:
      return false
    if idx > 0 and offsets[idx] != offsets[idx - 1] + counts[idx - 1]:
      return false
    totalCount += counts[idx]

  result = (totalCount == particleCount)


func isValidCellIndex*(cellIdx, gridW, gridH: int): bool =
  result = cellIdx >= 0 and cellIdx < gridW * gridH


func isValidCellCoords*(cx, cy, gridW, gridH: int): bool =
  result = cx >= 0 and cx < gridW and cy >= 0 and cy < gridH
