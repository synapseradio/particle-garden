# The panel's GardenAPI interface is the one tools/garden_api_ts.nim writes
# from GARDEN_API, and a declared type admits only what Nim installs.

import std/unittest
import ../src/api/garden_api_decl
import ../tools/garden_api_ts

const API_NAMES_TESTS_LOADED* = true

suite "gardenAPI declaration":
  test "the committed GardenAPI interface is what the generator writes from GARDEN_API":
    check readFile(OutPath) == gardenApiTs()

  # web_api.nim's install macro fails the build on each disagreement this
  # relation reports.
  test "a declared type admits only what the installed Nim type crosses as":
    check typeAgrees("number", tsOfNim("float"))
    check typeAgrees("number", tsOfNim("int"))
    check typeAgrees("void", tsOfNim(""))
    check typeAgrees("Float32Array", tsOfNim("Float32Array"))
    check typeAgrees("MidiState", tsOfNim("cstring"))
    check typeAgrees("ParamDescriptor[]", tsOfNim("JsObject"))
    check typeAgrees("(stats: StatsSample) => void", FunctionType)
    check not typeAgrees("string", tsOfNim("int"))
    check not typeAgrees("void", tsOfNim("bool"))
    check not typeAgrees("number", tsOfNim("JsObject"))
    check not typeAgrees("ParamDescriptor[]", tsOfNim("int"))
    check not typeAgrees("number", FunctionType)
    check not typeAgrees("() => void", tsOfNim("JsObject"))
    check not typeAgrees("number", tsOfNim("seq[int]"))
