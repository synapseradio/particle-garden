# Dimensions only; the grid itself is built on the GPU.

from std/jsffi import JsObject
import config
import ../core/grid_core

type
  GridDimensions* = ref object of JsObject
    gridW*: int
    gridH*: int
    cellSize*: int

var gridW*: int = 0
var gridH*: int = 0
var cellSize*: int = 0

var gridTimeMs*: float = 0.0

proc computeGridDimensions*(canvasWidth: int, canvasHeight: int): GridDimensions =
  ## Dimensions come from WORLD size, so the canvas parameters are unused.

  (gridW, gridH, cellSize) = grid_core.computeGridDims(
    int(config.WORLD_W), int(config.WORLD_H), CONFIG.interactionRadius)

  result = GridDimensions()
  result.gridW = gridW
  result.gridH = gridH
  result.cellSize = cellSize


