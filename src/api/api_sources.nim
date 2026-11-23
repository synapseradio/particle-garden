# The audio and MIDI transports' hooks and the audio meter's subscribers.

when defined(js):
  from std/jsffi import JsObject, toJs, `[]=`

  from ../bindings/js_interop import newJsObject, jsNull

  import ../control/audio_core
  from ../control/midi_core import MidiState

  # A per-frame push with its own subscriber list, on the frame clock rather than
  # the fps window. audio_input sits a layer above this file, so it hands its
  # hooks in through registerAudioControl.
  var audioCallbacks*: seq[tuple[id: int, callback: proc(sample: JsObject)]] = @[]
  var audioSubscriberSeq* = 0
  var audioStartHook*: proc() = nil
  var audioStopHook*: proc() = nil
  var audioCurrentStateHook*: proc(): ListenState = nil
  var audioSourcesHook*: proc(): JsObject = nil

  proc registerAudioControl*(start, stop: proc(); currentState: proc(): ListenState;
      sources: proc(): JsObject) =
    audioStartHook = start
    audioStopHook = stop
    audioCurrentStateHook = currentState
    audioSourcesHook = sources

  # MIDI hooks on the same terms: midi_input hands them in when app.nim calls
  # midi_input.wireMidiControl; absent, the transport answers Unavailable.
  var midiConnectHook*: proc() = nil
  var midiDisconnectHook*: proc() = nil
  var midiStateHook*: proc(): MidiState = nil
  var midiPortsHook*: proc(): seq[tuple[id, name: string]] = nil

  proc registerMidiControl*(connect, disconnect: proc();
      state: proc(): MidiState; ports: proc(): seq[tuple[id, name: string]]) =
    midiConnectHook = connect
    midiDisconnectHook = disconnect
    midiStateHook = state
    midiPortsHook = ports

  proc buildAudioSample*(state: ListenState; features: AudioFeatures): JsObject =
    result = newJsObject()
    result["state"] = toJs(cstring($state))
    result["loudness"] = toJs(features.loudness)
    result["bass"] = toJs(features.bass)
    result["mid"] = toJs(features.mid)
    result["high"] = toJs(features.high)
    result["brightness"] = toJs(features.brightness)
    result["onset"] =
      if features.onset.fired: toJs(features.onset.energy) else: jsNull

  proc pushAudio*(state: ListenState; features: AudioFeatures) =
    if audioCallbacks.len == 0:
      return
    let sample = buildAudioSample(state, features)
    for entry in audioCallbacks:
      entry.callback(sample)
