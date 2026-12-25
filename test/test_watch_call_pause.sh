#!/bin/bash
# Run the iPhone's pause for a call taken on another device (`CallPause`, WatchBridge.swift) under macOS Swift: music
# that comes back right after the call connects is paused and played again when the call ends, unless the user
# changed it meanwhile.
set -euo pipefail
cd "$(dirname "$0")/.."
{
echo 'import Foundation'
sed -n '/^\/\/ MARK: CallPause (begin)/,/^\/\/ MARK: CallPause (end)/p' ios/Runner/WatchBridge.swift
cat <<'SWIFT'
let t0 = Date(timeIntervalSince1970: 1_000_000)
func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
func expect(_ got: CallPause.Command?, _ want: CallPause.Command?, _ why: String) {
    precondition(got == want, "\(why): got \(String(describing: got)), want \(String(describing: want))")
}
let a = UUID(), b = UUID()

// The usual case: iOS hands the audio back a quarter of a second after the call is taken on the watch.
var p = CallPause()
expect(p.callChanged(a, ended: false, connected: false, isPlaying: false, canAsk: true, now: at(0)), nil, "ringing does nothing")
expect(p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(1)), nil, "connected, music paused")
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(1.25)), .pause, "music back right after: paused")
expect(p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(1.4)), nil, "the pause seen")
expect(p.callChanged(a, ended: true, connected: true, isPlaying: false, canAsk: true, now: at(60)), .playAfterCall, "call over: plays again")

// Already playing when the call connects.
p = CallPause()
expect(p.callChanged(a, ended: false, connected: true, isPlaying: true, canAsk: true, now: at(0)), .pause, "playing at connect: paused")

// Music started later than `resumeWindow` is the user's choice.
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(CallPause.resumeWindow + 1)), nil, "late play is the user's")
expect(p.callChanged(a, ended: true, connected: true, isPlaying: true, canAsk: true, now: at(60)), nil, "nothing to resume")

// The user plays again during the call: its end leaves the music alone.
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(0.3)), .pause, "paused")
expect(p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(0.4)), nil, "pause seen")
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(2)), nil, "the user overrides")
expect(p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(30)), nil, "the user pauses again")
expect(p.callChanged(a, ended: true, connected: true, isPlaying: false, canAsk: true, now: at(60)), nil, "no play after an override")

// The call ends before Finamp's state shows the pause: plays again if the pause lands within `pauseLandsWithin`.
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(0.3)), .pause, "paused")
expect(p.callChanged(a, ended: true, connected: true, isPlaying: true, canAsk: true, now: at(0.5)), nil, "ended before the pause showed")
expect(p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(1)), .playAfterEarlyEnd, "the pause lands: plays again")
// ...and a pause seen later is the user's.
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
_ = p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(0.3))
_ = p.callChanged(a, ended: true, connected: true, isPlaying: true, canAsk: true, now: at(0.5))
expect(p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(0.5 + CallPause.pauseLandsWithin)), nil, "a late pause is the user's")
// ...and a new call forgets the old one's unseen pause.
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
_ = p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(0.3))
_ = p.callChanged(a, ended: true, connected: true, isPlaying: true, canAsk: true, now: at(0.5))
expect(p.callChanged(b, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(1)), nil, "a new call")
expect(p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(1.2)), nil, "the old pause forgotten")

// Two calls: the music waits for the last one to end.
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
_ = p.callChanged(b, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0.1))
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(0.3)), .pause, "paused")
_ = p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(0.4))
expect(p.callChanged(a, ended: true, connected: true, isPlaying: false, canAsk: true, now: at(30)), nil, "one call still on")
expect(p.callChanged(b, ended: true, connected: true, isPlaying: false, canAsk: true, now: at(60)), .playAfterCall, "the last ends")

// The watch app removed during a call it paused: the call's end plays nothing (Finamp as without the watch app).
p = CallPause()
_ = p.callChanged(a, ended: false, connected: true, isPlaying: false, canAsk: true, now: at(0))
expect(p.nowPlayingChanged(isPlaying: true, canAsk: true, now: at(0.3)), .pause, "paused")
_ = p.nowPlayingChanged(isPlaying: false, canAsk: true, now: at(0.4))
p.reset()
expect(p.callChanged(a, ended: true, connected: true, isPlaying: false, canAsk: false, now: at(60)), nil, "removed: no play")

// Never asked without a paired, active watch; a call never connected ends with nothing.
p = CallPause()
expect(p.callChanged(a, ended: false, connected: true, isPlaying: true, canAsk: false, now: at(0)), nil, "no watch: no pause")
p = CallPause()
expect(p.callChanged(a, ended: true, connected: false, isPlaying: false, canAsk: true, now: at(0)), nil, "declined call")
print("CallPause passed")
SWIFT
} | swift -
