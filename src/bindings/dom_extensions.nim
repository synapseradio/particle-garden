from std/dom import
  Element, InputElement, Document, Window, EventTarget, Node,
  ClassList, Event, MouseEvent, TouchEvent, KeyboardEvent

from std/jsffi import JsObject

type
  HTMLElement* = Element

  HTMLInputElement* = InputElement

type
  HTMLCanvasElement* = ref object of Element
    width* {.importjs: "width".}: int
    height* {.importjs: "height".}: int

type
  WheelEvent* = ref object of Event
    ## std/dom has no WheelEvent; only the fields the camera reads are declared.
    deltaY* {.importjs: "deltaY".}: float
      ## Positive scrolls down/away, which zooms out.
    deltaX* {.importjs: "deltaX".}: float
    offsetX* {.importjs: "offsetX".}: float
      ## Relative to the target's padding edge: canvas coordinates, which the zoom anchor needs.
    offsetY* {.importjs: "offsetY".}: float
    ctrlKey* {.importjs: "ctrlKey".}: bool
      ## A trackpad pinch arrives as a ctrl-wheel event with no key touched, which is how pinch-to-zoom is detected.
      ## https://developer.mozilla.org/en-US/docs/Web/API/MouseEvent/ctrlKey
    metaKey* {.importjs: "metaKey".}: bool

proc addEventListener*(et: EventTarget, event: cstring, handler: proc(e: WheelEvent)) {.importjs: "#.addEventListener(#, #)".}

proc addNonPassiveEventListener*(et: EventTarget, event: cstring, handler: proc(e: WheelEvent)) {.importjs: "#.addEventListener(#, #, {passive: false})".}
  ## A passive listener cannot preventDefault, and the browser drops the call silently. Element targets default to non-passive, but window and document do not.
  ## https://developer.mozilla.org/en-US/docs/Web/API/EventTarget/addEventListener

proc getContext*(canvas: HTMLCanvasElement, contextType: cstring): JsObject {.importjs: "#.getContext(#)".}

proc getContext*(canvas: HTMLCanvasElement, contextType: cstring, options: JsObject): JsObject {.importjs: "#.getContext(#, #)".}

proc toDataURL*(canvas: HTMLCanvasElement): cstring {.importjs: "#.toDataURL()".}

proc toDataURL*(canvas: HTMLCanvasElement, mimeType: cstring): cstring {.importjs: "#.toDataURL(#)".}

proc toDataURL*(canvas: HTMLCanvasElement, mimeType: cstring, quality: float): cstring {.importjs: "#.toDataURL(#, #)".}

var domDocument* {.importjs: "document", nodecl.}: Document

var domWindow* {.importjs: "window", nodecl.}: Window

proc addEventListener*(et: EventTarget, event: cstring, handler: proc()) {.importjs: "#.addEventListener(#, #)".}

proc addEventListener*(et: EventTarget, event: cstring, handler: proc(), useCapture: bool) {.importjs: "#.addEventListener(#, #, #)".}

proc addEventListener*(et: EventTarget, event: cstring, handler: proc(e: Event)) {.importjs: "#.addEventListener(#, #)".}

proc addEventListener*(et: EventTarget, event: cstring, handler: proc(e: MouseEvent)) {.importjs: "#.addEventListener(#, #)".}

proc addEventListener*(et: EventTarget, event: cstring, handler: proc(e: TouchEvent)) {.importjs: "#.addEventListener(#, #)".}

proc addEventListener*(et: EventTarget, event: cstring, handler: proc(e: KeyboardEvent)) {.importjs: "#.addEventListener(#, #)".}


proc setClass*(c: ClassList, class: cstring, present: bool): bool {.importjs: "#.toggle(#, #)".}
  ## classList.toggle with `force`, which std/dom lacks.

proc forEach*(elements: seq[Element], callback: proc(el: Element)) {.importjs: "#.forEach(#)".}

proc dataset*(el: Element): JsObject {.importjs: "#.dataset".}

proc toHTMLInputElement*(el: Element): HTMLInputElement {.inline.} =
  cast[HTMLInputElement](el)

proc toHTMLCanvasElement*(el: Element): HTMLCanvasElement {.inline.} =
  cast[HTMLCanvasElement](el)

proc toHTMLElement*(el: Element): HTMLElement {.inline.} =
  cast[HTMLElement](el)
