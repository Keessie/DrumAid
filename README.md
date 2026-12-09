# DrumAid – practice app (stems, speed, metronome, beat detection, bar notes)

Four pages, switched with the four icons at the top:

| Icon | Page | What it does |
|------|------|--------------|
| star | **Favourites** | All stem-processed songs. Tap to open in the Player, swipe to delete. |
| waveform+ | **Process** | Pick an mp3, split it into drums / bass / other / vocals (non-realtime, progress bar + log). |
| play | **Player** | Play/pause, restart, rewind / fast-forward (tap = 10 s, hold = scan), seek bar, speed 25-150 % without pitch change, metronome with beat dots, per-stem level / mute / solo, presets (All, Drums only, Minus drums). |
| gear | **Settings** | Stem file format (AAC/WAV), experimental compute modes, click volume + timing calibration, default beats per bar, storage, delete all. |

## Update an existing checkout

Unzip over your existing DrumAid folder (overwrite when asked). Your `Models/`, `.cache/`
and Xcode signing team are kept.

```bash
./build.sh open        # regenerates the project and opens Xcode
```

First time on a machine: `./setup.sh` (installs XcodeGen, downloads + compiles the model).
Your signing team is stored in `local.xcconfig` (picked up automatically from an existing project,
or set it with `./build.sh team ABCDE12345`), so regenerating the project no longer wipes it.

## Where things live

```
Documents/Songs/<uuid>/{drums,bass,other,vocals}.m4a + meta.json
```
Visible in the Files app (On My iPhone > DrumAid > Songs).

## Architecture

```
DrumAid/
  DrumAidApp.swift / ContentView.swift   app entry + top icon bar
  AppModel.swift                         owns store, player, processor, selected tab
  Song.swift                             Song model, BeatGrid, SongStore (library on disk)
  StemConfig.swift                       constants + AppSettings (UserDefaults keys)
  StemSeparator.swift                    decode -> Core ML HTDemucs -> overlap-add -> stem files
  SeparationViewModel.swift              Process page logic, background task, log
  PlayerEngine.swift                     AVAudioEngine playback, time stretch, metronome
  FavouritesView / ProcessView / PlayerView / SettingsView
```

### Player engine in short

```
4 x player node -> stem mixer -> AVAudioUnitTimePitch -> main mixer
                       click player ------------------------^
```
* One time-stretch unit for all stems: perfectly in sync, one unit of CPU.
* Position is computed from a host-clock anchor (start time, start position, rate), not polled.
* The metronome schedules clicks on the same host clock from a beat list, converting media time to
  host time with the current rate, so clicks stay locked at any speed. The time-stretch latency is
  compensated; Settings has a manual click-timing offset for fine calibration.
* Beats come from `Song.detectedBeats` when present, otherwise from a manual grid (BPM, beat-1
  position, beats per bar, editable in the Player: tap tempo, "Beat 1 = here", nudge).

## Not done yet (next steps)

1. **Beat detection** (Beat This!) on the drum stem -> fill `Song.detectedBeats` after processing.
   The player and metronome already use them when present (tempo changes included).
2. Better time stretching (Rubber Band / Signalsmith Stretch) if AVAudioUnitTimePitch sounds smeared
   on kick/snare at low speeds.
3. Per-song memory of stem levels / speed, rename songs, loop A-B, lock-screen controls.
4. Processing in the background (currently the app must stay in the foreground).

## Known caveats

* Core ML GPU modes crash the app on device, so processing is CPU-only unless you enable
  "Experimental compute modes" in Settings.
* Untested on device by me: compile errors are possible; paste them and I will fix them.


---

## v3: beat detection, bars, notes

* **Beat / bar / meter detection** runs automatically as the last step of Process (drum stem only), or on
  demand for older songs (Player > Metronome > "Beats, bars & tempo" > Detect / Re-analyze).
  It follows tempo changes (local tempo curve + dynamic-programming beat tracking) and the metronome
  schedules clicks from the detected beat list, so it follows the real drummer / tempo drift.
* **Counter**: big bar number + beat dots, always visible while playing (also with the metronome off).
* **Next four bars lane**: current bar + the next three, with note flags and note text; the bar right
  after the current one gets an orange outline when it has a note, so a fill is visible before it arrives.
  Tap any bar to add / edit a note there. Quick-add chips: Fill, Break, Stop, Crash, Half-time ...
* **Notes** are anchored to a *time* (the start of the bar) and stored in
  `Documents/Songs/<id>/notes.json` (time, bar number as last seen, text). Because the anchor is the time,
  notes stay on the right music when you re-analyze or fix bar lines; their bar numbers update.
  The Share button exports a plain "Bar 33 | 1:23.4 | Fill into chorus" list.
* **Corrections** (because detection is not perfect): beats per bar, bar lines 1 beat earlier/later,
  "Beat 1 = here", "Bar 1 = here" (bar numbering), tempo x2 and /2, nudge all beats +-10 ms, manual grid fallback.

### 4/4 vs 6/8
* Binary vs ternary is decided from where the drum onsets fall between the beats (halves vs thirds).
* Ternary: 6/8 (felt in two) vs 12/8 / shuffle (felt in four) look the same in drums; the app picks by pulse
  speed (< 105 BPM = 2 beats/bar, otherwise 4) and you can change beats per bar with the stepper.
* Binary 2/4 vs 4/4 cannot be told apart from drums either: 4/4 is chosen. 3/4, 5/4, 7/4 are detected.

### Verification
`tools/` holds a Python reference detector (`beat_reference.py`), a synthetic drum-track generator with
ground truth (`synth.py`, `synth_random.py`) and evaluation scripts. The Swift code in `DrumAid/Core/`
is a step-by-step port. Results of the *Python reference* on synthetic drum tracks
(F-measure tolerance 70 ms; "songs" = random generated songs with jitter, bleed noise, fills, breaks,
count-ins, tempo drift and sudden tempo changes):

| set | songs | beats F >= 0.9 | meter correct | downbeats F >= 0.9 |
|-----|-------|----------------|---------------|--------------------|
| fixed patterns (8) | 8 | 100% | 100% | 100% |
| random, tuned on | 24 | 96% | 100% | 79% |
| random, held out (never tuned on) | 60 | 85% | 93% | 63% |

Beat timing is accurate (median error ~0-3 ms on matched beats). The weak spot is the **downbeat**
(which beat is "1"): with only drums, beats 1 and 3 of a typical kick-snare groove sound identical.
Hence the correction buttons. Tempo octave errors (e.g. 75 vs 150 BPM) are the other known failure: use x2 or /2.
Real music has not been tested here (no audio available in the sandbox): please try several songs.

`./build.sh test` runs `Tests/BeatAnalyzerTests.swift` on a simulator: it feeds 6 synthetic tracks
to the Swift detector and checks (1) beats, meter and downbeats against ground truth and (2) agreement with
the Python reference within 20 ms, plus FFT-vs-DFT and beat-tools unit tests.


---

## v4: player layout

* **One combined playback block**: big bar number + round beat dots on top, a thin lane with the current and
  next three bars, and the timeline underneath.
* **Flags on the timeline**: every note shows as a flag above the seek bar at its position; tap a flag to jump
  there (Settings > Flags > "Jump run-up" can start 1-4 bars earlier).
* **Flag color** is selectable in Settings. Flagged bars in the lane are filled with it (with the note text),
  and the big bar number turns that color while you are in a flagged bar.
* **Notes**: tap the bar number (or the + next to it) to open the inline editor for the current bar; tap again
  (it turns into an x) to close it. Tapping a bar in the lane or the pencil in the notes list edits that note.
  The old Add button in the notes list is gone.
* **Tempo**: a BPM number with - and + (hold to repeat), shown as song BPM x speed, with the percentage below.
  Tap the number to reset to 100 %. The metronome toggle sits next to it; the "Beats, bars & tempo" group stays.


---

## v5: drum transcription (ADTOF), Study tab, density timeline, MIDI export

**Model.** `ModelSources/ADTOF.mlpackage` is ADTOF-PyTorch converted with your `convert_adtof_coreml.py`
(`--frames 400`, FLOAT32). `./setup.sh` compiles it to `Models/adtof.mlmodelc`. The Swift code reads the number of frames per
call from the model, so your own 100-frame `ADTOF.mlpackage` also works (drop it in `ModelSources/`, run `./setup.sh`).

**Pipeline.** drum stem -> mono 44.1 kHz -> STFT 2048/441 + 84-band log filterbank (Swift) -> Core ML in 400-frame windows with
50 % overlap (triangular merge) -> peak picking (port of ADTOF's) -> `drums.json` (time, class, strength per hit).
It runs automatically after beat detection (Settings > Drum transcription), or per song from the Study tab.

**Study tab.** Every bar as a drum grid: cymbals / hi-hat / toms / snare / kick lanes, beat lines and subdivision lines
(16ths, or triplets for ternary songs), hits placed by their real timing inside the bar's beats. Follows the playhead,
tap a bar to jump, notes and flags show on their bars. Export MIDI: General MIDI drum notes (channel 10) with a tempo map
that follows the detected beats and the right time signature, so the notes land on the bar grid of a DAW.

**Density timeline.** In the Player the seek bar becomes a density strip (how much is being played per half second), so
busy parts stand out from verse backbeats. Drag to scrub; flags stay on top. Settings > Timeline style switches back to
the plain slider.

### Verification

| what | result |
|------|--------|
| NumPy front-end vs the ADTOF-PyTorch package | filterbank identical, features max diff 5e-7 |
| peak picking vs the package | identical hits on all 5 classes |
| reproduces your `output.mid` on `rock44.wav` | 27 kick / 22 snare / 82 hi-hat / 1 cymbal |
| MIDI writer | timing error 0.0000 ms against mido, binary + ternary |
| ADTOF hits vs synthetic truth, full sequence | F = 0.935 (kick/snare/hat/cymbal, 30 ms) |
| 100-frame windows | F = 0.903 (about 3 points lost) |
| 400-frame windows (shipped) | F = 0.929 |
| 800-frame windows | F = 0.943 |

The Swift port is checked by `./build.sh test`: features, chunk merge and peak picking against golden data from the Python
reference, the MIDI bytes against the Python writer, and **the Core ML model against the PyTorch activations** (this one needs
macOS, it is the check I could not run). Synthetic drums are easier than real music: please try real songs.

### Should ADTOF replace the FFT beat tracker?
Measured on 80 held-out synthetic songs, same tracker with a different onset source:

| onset source | beats F >= 0.9 | meter ok | downbeats F >= 0.9 |
|---|---|---|---|
| FFT flux (current) | 85 % | 91 % | 62 % |
| ADTOF activations | 85 % | 93 % | 59 % |
| ADTOF + separate cymbal cue | 85 % | 93 % | 64 % |

No real gain: beat accuracy is not limited by onset detection but by what drums alone can tell (1 vs 3 in a kick/snare groove).
So the FFT tracker stays the default; the experiment is in `tools/adtof_beats_experiment.py`.

License note: the ADTOF-PyTorch repository has no LICENSE file and the weights derive from the ADTOF dataset; check the
terms before publishing the app.


---

## v6: new navigation, dock, theme, notes with colors, snapping lane, notation prototype

**Navigation.** Four tabs: Favourites, Player, Study, Settings. The Process page is gone.
* **Favourites** is home. The big plus at the bottom picks audio (several files at once). A new file shows greyed with a small
  *Process* button (stems + beats + transcription together); while it runs the button is a plain percentage (with a cancel x),
  waiting songs show *Queued*. Tap a title to open it in the Player; the chevron opens song options (re-process from the stored
  source audio, re-detect beats, re-transcribe, export MIDI / notes / stems, rename, delete). Processing happens in a temporary
  folder, so a cancelled re-process never damages an existing song. The imported original is deleted after a successful run
  (you said no to keeping a copy); Settings > *Keep source audio* keeps it, which is what *re-process everything* needs. The processing log moved to Settings.
* **Dock** (Player and Study): restart, rewind, play/pause, fast-forward, a BPM button (tap: metronome on/off and tempo -/+,
  hold the -/+ to repeat), a quick-note flag (one tap = a colored flag on the current bar), and a reserved repeat button.
* **Study** has the beat-grid tools (moved from the Player), a readout of how kick/snare hits line up with the beat lines
  ("grid 12 ms early" with a one-tap *Move grid*), the *hit timing offset*, and full note editing.
* **Player**: counter + dots, the next four bars (now draggable, see below) and the timeline with flags, plus the stem mixer.

**Dragging the four bars.** Drag the lane left/right; it previews the bars you would land on and, on release, jumps there.
*Snap* chooses where it lands: every bar, or the first bar of a 4 / 8 / 16-bar section (by the bar numbers you see).

**Notes** have a color each (presets: Fill red, Break purple, Stop pink, Crash orange, Half-time blue, Tempo change green,
Section yellow; or any of the 7 colors). The lane, timeline flags and the big bar number use the note's color. The default
flag color is yellow (Settings).

**Remembered between sessions:** metronome on/off, each song's practice speed, beat-grid edits, bar numbering, notes (+ colors).

**Look.** Dark charcoal with kit colors: maple (kick), cream drumhead (snare), copper (toms), chrome (hi-hat), brass/bronze
(cymbals and highlights).

**Fixes.** The audio session is configured and activated off the main thread (iOS 27 asynchronous `activate`, `setActive` on a
background queue on older versions), which removes the "UI unresponsiveness" warning. The exported MIDI is now built when you
export, so it always matches the current beat grid (it could be stale after a bar-line shift before).

**Transcription timing.** On synthetic drums ADTOF places hits 6-8 ms before the true onsets (kick -7.4, snare -7.8, hi-hat -6.1,
cymbals -6.7 ms, spread +-3 ms). The *hit timing offset* (default +7 ms) compensates; check it on real songs.

**Tests added:** `LibraryTests` (library save/reload incl. speed, beats, bar numbering, notes with colors, hits; old meta files still
load; grid/hit alignment; bar snapping; notes export). Run with `./build.sh test`.

### Notation prototype (`tools/notation_mock.py`)
Run `tools/get_bravura.sh`, then the script in the conda env: it takes ADTOF hits and our detected beats, quantises to a 16th (or
triplet) grid per bar, builds two voices (hands up, kick down), durations, rests and beams, and engraves with the Bravura music
font. Nothing of this is in the app yet; it is for judging the look.


### Signing (Xcode "requires a development team")
Your team and the bundle id live in `local.xcconfig`, which is read by ALL targets (app and tests), so regenerating the
project no longer loses them.
* Set it once: `./build.sh team YOURTEAMID` (add a unique bundle id as a second argument if Xcode says `com.example.drumaid`
  is not available: `./build.sh team YOURTEAMID com.yourname.drumaid`).
* Or pick the team in Xcode, then run `./build.sh regen`; the team is copied from the project into `local.xcconfig`.
* Find your team id: after choosing the team in Xcode, `grep -m1 DEVELOPMENT_TEAM DrumAid.xcodeproj/project.pbxproj`.
* After regenerating, close and reopen the project in Xcode.


---

## v7: independent nudges, snappier start, tidier Study

* **Study > Align** (one compact panel; the summary stays visible when collapsed):
  * *Hits* nudge (-10 / -1 / +1 / +10 ms, 0 resets): moves ONLY the drum transcription, saved per song, on top of the global
    offset from Settings. Display, hit ticks and the MIDI export all follow it.
  * *Grid* nudge: moves only the beat grid (bar lines and the metronome click). The hits do not move with it.
  * *Kick/snare vs grid*: the measured offset, with **Move grid** and **Move hits** so you choose which of the two is wrong.
  * *Hear the hits as ticks*: a short tick on every transcribed hit (different pitch per drum), so you can HEAR whether the
    transcription sits on the music. Nudge the hits until the ticks sit on the drums.
  * The long explanations are gone; the rarely needed grid tools are behind "More grid tools".
* **Study page**: no big "Study" title, no legend with hit counts.
* **Playback start**: the audio session is activated at app launch; stopping, seeking and loading now schedule the stem files on a
  background queue and keep them ready, so pressing play only starts the players. The Xcode console prints
  `[DrumAid] play pressed -> players started in N ms (prepared | scheduled on demand)`.
* Per-song hit offset is covered by the library round-trip test.

## v8: Phase 1, playback timing

* **Memory preload**: whenever playback is stopped, the first 4 s of every stem are decoded into memory (on a background queue) and
  scheduled as buffers, the rest streams from the file. Pressing play only starts the players (lead 60 ms instead of 120 ms).
  A start that must schedule on demand (seek while playing) preloads 1.5 s.
* **One clock** (`PlaybackClock` in `Core/PlaybackTiming.swift`) drives position, clicks and hit ticks.
* **Measured, not assumed** (all in `PlayerEngine`, section "Start and drift measurement"):
  late-start check from the players' own frame counter, heard-start latency from a tap on the stretch unit's output,
  drift check every 250 ms (corrects > 10 ms), summary when playback stops. Everything is written to
  **Settings > Alignment & timing > Playback log** (Copy button) and to the Xcode console as `[DrumAid] ...`.
* **Reset all alignment** (Settings): click timing 0 ms, transcription timing back to the default, per-song nudges and bar-number
  shifts removed, beat grids detected again from the drum stems. Notes, flags and playback speeds stay.
* Tests: `Tests/PlaybackTimingTests.swift`; Python mirror `tools/playback_timing_reference.py`.

### v8.1
* Second onset tap before the stretch unit (stem mixer output). The playback log gets a `split:` line that separates the delay of the
  players/mixer from the delay added by the time-stretch unit. First device log of v8 showed 443 ms of unexplained start delay.

### v8.2
* v8.1 device log: the time-stretch unit really adds ~0.8 s (reports 93-96 ms), at 100 % and 94 %, from the start and after a seek.
  The click only knew the reported latency, so it ran ~0.7 s ahead of the music.
* At exactly 100 % the stretch unit is bypassed (Settings > Alignment & timing > "Skip time stretch at 100 %", default on); crossing 100 %
  restarts the players at the same position. Other speeds keep the unit; a repeatable unexplained delay (two starts agree within 30 ms,
  up to 1.5 s) is built into the clock so the clicks follow the music. Delay is remembered per path (bypassed / in path) and per audio route.

### v8.3
* v8.2 device log: with the stretch unit bypassed the tap behind it still read ~1.2 s later than the tap in front of it, so the tap
  measurement behind the stretch unit is not trustworthy, and the compensation built from it made the clicks wait for the music.
  Automatic compensation is removed. The start-latency taps are now a diagnostic (Settings, default off); the tap in front of the
  stretch unit agreed with the players' own counter (+121 ms vs +129 ms), the one behind it did not.
* The late-start check, the drift check, the memory preload and the 100 % bypass stay. Click timing slider: -500..500 ms.

### v8.4: triage tooling
* Settings > Alignment & timing > **Create sync test song**: a synthetic song (120 BPM, thump on every beat from 1.0 s, higher on beat 1,
  exact beat list and exact transcription hits). No separation, beat detection or transcription is involved, so any offset between the
  metronome click and the thump is the audio path alone. Ladder: 100 % (stretch bypassed) -> hit ticks -> a real song -> 97 % (stretch in path).

### v9: Phase 2, Align panel
* Study > Align has two independent rows. **Metronome timing**: -beat / +beat (which beat is "1"; the click's fine timing is the global
  Click timing setting, the audio path). **Transcription timing**: -beat, -3 ms, +3 ms, +beat, 0 (never moves the grid). Header: `hits +X ms`.
  Removed from the panel: "vs grid" readout, Move grid / Move hits, grid ms nudge, hit ticks (now in Settings), bar-line buttons,
  detection buttons, x2 and /2 (now in the dock's tempo panel; they only change the beat grid, never the transcription).
* Study grid: yellow dot above each bar's first beat; long-press any beat = "Beat 1 here"; tap = jump to the bar.
* Sync test song: its hits now carry a per-song offset that cancels the global +7 ms, so the exact hits show 0 ms.

### v9.1
* Align: both rows are now `[-beat] ---o--- [+beat]` sliders with a live ms readout and a `0` button. The slider covers one beat of the song
  (+-500 ms at 120 BPM); the beat buttons step further. **Metronome timing** is a per-song ms shift of the whole beat grid (bar lines + click),
  stored as `metronomeOffsetMs` and applied on top of the beats (the detected beats are not rewritten); `-beat/+beat` still choose which beat is 1.
  **Transcription timing** is the per-song hit offset (the header and the readout show the total including the global +7 ms).
  Live while dragging, saved when released. Re-detecting beats and Reset all alignment clear the metronome shift.

### v10
* The time-stretch unit is always in the path (also at 100 %): one path, no special case. The bypass setting is gone.
* **Audio delay** (Settings > Alignment & timing, default 199 ms): the measured remainder of the stem path (user's sync test song, 95 % and 103 %:
  grid +199 ms). It is built into the playback clock, so the click, the hit ticks and the position all follow the heard music. Changing it
  while playing takes effect at once. Check it again on another output (route changes are logged).
* Transcription timing: `-beat/+beat` now store a whole-beat shift (scales with the tempo) next to the fine slider, so the slider keeps its full
  +-1 beat range after a beat step. The slider readout shows e.g. `+2 beat  -12 ms`; the header shows the total. Metronome `-beat/+beat` still
  choose which beat is 1.
* Analyzer check (tools/evaluate.py, 16 synthetic grooves): beat F 1.000 everywhere, timing bias -2..0 ms. The analyzer is not the source of a ~200 ms offset on exact material.

### v11
* Hit offset default +13 ms (was +7; the user found notes about 6 ms too early on real music). The stored value of an existing install stays until "Reset all alignment".
* Removed the audio-tap start measurement and its logic (it read 0.8-1.2 s too late); the late-start and drift checks and the playback log stay.
* **Full timeline (Phase 3)**: `BeatTools.covering` extends the beat list backwards in whole bars to the bar that contains t = 0 and forwards to the end
  of the song, at the local tempo at each end. A silent intro now shows as empty bars, bar 1 is the bar the song starts in, and the metronome keeps ticking
  through silent parts. Detected beats are untouched (`beatPrefix` maps indices for the downbeat tools). MIDI export keeps the plain beats; the notes
  export uses the full timeline. An old per-song "Bar 1 = here" shift refers to the old numbering: set it again or re-detect.
* `tools/notation_preview.py` + `tools/get_bravura.sh`: preview of the planned notation (white noteheads, 2 bars per line, counting line, flag labels, playhead).
  Tests: `Tests/PlaybackTimingTests.swift` (covering) and `tools/covering_reference.py`.

### v12: notation in Study
* **Study > Grid | Notation** switch (remembered). Notation: two bars per line, percussion clef, time signature on the first line, counting line
  (1 e & a / 1 & a for triplets / 1 la li in 6/8), coloured flag label per bar (tap the number/flag area to edit the note, tap the staff to jump
  to the bar), bronze playhead, **all noteheads white**, hands up (snare, toms, hi-hat x, cymbal x with ledger line), kick down, feet rests hidden.
* `Core/DrumNotation.swift`: bar quantiser. Grid chosen per bar from the hits (16th, or triplets when their mean residual is clearly smaller; always
  triplets in a compound meter), hits up to 1/8 beat before a bar line belong to that bar, two voices, durations, rests, beam levels.
  Tests: `Tests/DrumNotationTests.swift`; Python mirror `tools/notation_reference.py` (also compared with the prototype quantiser in notation_mock.py).
* `NotationGlyphs.swift`: Bravura (SIL OFL, `Resources/Bravura.otf`) as glyph outlines via CoreText; `NotationView.swift`: the painter (SwiftUI Canvas).
  `tools/notation_swift_mirror.py` renders the same geometry in Python at iPhone size for a visual check without a Swift compiler.
* Not done yet: ties, dotted figures beyond a dotted eighth/quarter, open/closed hi-hat, a whole-bar rest for silent bars (they show beat rests),
  one bar per line for very dense bars.

### v13
* **Bar 1 starts at t = 0** (`BeatTools.barLayout`): the grid is extended only to t = 0, not before it; when the song starts in the middle of a bar those
  first beats form a short pick-up bar 1, so tapping bar 1 puts the playhead at the real start. Bar numbers, notes export (`BarMap`) and the player use the same layout.
  The old "bar before 0" behaviour of v11/v12 is gone (a per-song "Bar 1 = here" shift may need to be set again).
* Notation: the counting line is gone; hand rests only where neither voice plays in a beat (a beat with only bass drum notes shows none, `NotatedBar.handRests`);
  taps on the clef area count for the first bar of the line; add-note button (+, 15 pt) at the top right of bars without a note; rows are shorter.
  Grid view: the +/pencil icon is 25 % bigger.
* Player: dragging the progress bar / density strip now updates the position, the bar numbers, the beat dots and the 4 upcoming bars live (`beginScrub / scrub / endScrub`);
  the audio jumps when you let go.
* Playback log: every start now logs `settings in effect` (audio delay, click timing, song metronome shift, transcription total, speed).

### v14: the metronome and the hit ticks run through the music's own path
* **Why:** with the click going straight to the output and the stems going through mixer -> time stretch -> output, every unknown delay in the
  stem path showed up as an offset that differs per device, route and iOS version (the user measured +199, then -175 ms on the same test song).
  Calibrating that is a chase. Instead there is nothing left to calibrate:
* The click player and the hit-tick player now connect to the **stem mixer** (same mixer, same stretch unit, same output) and are started on the **same host time as
  the stems**, so they share one sample timeline. Click / tick events are queued at `frame = (media time - start position) * sampleRate` (`MediaSchedule.plan`,
  0.4 s ahead of what the players have rendered, each event exactly once). Rate changes need no re-planning (the timeline is in media time), clicks are
  stretched together with the music.
* The clock (`PlaybackClock`) now only drives what is DRAWN. Its audible time = start + stretch latency + the hardware output latency + the new **Playhead delay**
  setting (default 0, display only). The old "Audio delay" setting (199 ms) is gone; stored per-song offsets measured against it are wrong now:
  **press Settings > Reset all alignment after installing.** 
* Not verified (needs a device): that a player started with `play(at:)` takes sample-time scheduling relative to its own start (the sync test song at 100 % and
  at e.g. 80 % must show click and thump together), how the click sounds after the stretch unit at slow speeds, and the size of the playhead-vs-sound offset.

### v14.1
* Metronome click and hit ticks are generated **pre-compressed for the current speed** (`ClickSynth`): the stretch unit lengthens them together with the music,
  so at 50 % the source is half as long and decays twice as fast, and they sound as long as at 100 %. Rebuilt on every speed change; clicks already queued keep the old buffer.
* Follow in the grid view scrolls to the current bar at the top (it left the previous bar on top before, so the playhead sat on the second line).

### v15: section repeat (loop)
* **Select**: in Study (Grid and Notation) press and hold the **top line of a bar** (the number / flag / + row), then drag over the bars; it snaps to whole bars, the
  selection shows green while dragging, releasing sets the loop and switches it on (a press without moving = that one bar). Tap on the top line still edits the note,
  tap on the bars still jumps there, long-press on a beat in the grid is still "Beat 1 here".
* **Control**: the dock's repeat button toggles the loop (green = on, disabled without a region, long-press = clear); a "Loop bars 5-8" chip above the bars does the same
  (tap = on/off, x = clear). The region is remembered per song (`loopStartBar` / `loopEndBar`); it is off when the song is opened.
* **Playback**: the stems are queued as the first pass (start position -> end of the section) and then the section as an in-memory buffer that the player repeats itself
  (`.loops`), so there is no gap at the wrap (sections up to 60 s; longer ones are queued as file segments, 6 repeats). Clicks and ticks follow the same timeline
  (`LoopMap`, `MediaSchedule.plan(... loop:)`); the displayed position wraps. Starting after the end of the section plays normally. Setting or clearing a loop
  while playing restarts the players at the current position (one short gap).
* Tests: `LoopMap` / loop scheduling in `Tests/PlaybackTimingTests.swift`, Python mirror in `tools/playback_timing_reference.py`.
* Not done: auto-scroll while dragging (the selection is limited to the bars on screen), handles to adjust a region, loop count / count-in.

### v16
* **Loop selection from anywhere on a bar** (press and hold, then drag), in the grid and the notation; the "beat 1 here" long-press in the grid is gone (use Align:
  Beat 1 = here, -beat / +beat). A hint line above the bars explains the gesture until a loop exists; the loop is green.
* **Autoscroll while dragging** a selection near the top or bottom edge (`LoopSelectionDriver`, `ScrollDriver`, `TrackedScroll` with iOS 18 `ScrollPosition`), and a small
  **scroll handle** on the right edge of both lists to run through a long song quickly. Deployment target is now iOS 18.
* **Notation layout**: the staff is stretched vertically (line spacing 1.3 x the glyph size, `NotationLayout.stretch`), shorter stems, tighter band above the staff;
  size and bars per line follow the width (`NotationLayout.plan`): 2 bars on a phone, 3 on an iPad in portrait, 4 in landscape.
* **iPad**: `TARGETED_DEVICE_FAMILY` 1,2 and all orientations on iPad (run `./build.sh regen`); Favourites, Player, Settings and the dock are limited to 760 pt wide and
  centred, the Study page uses the full width.
* `tools/notation_swift_mirror.py` renders the geometry for phone and iPad widths.

### v17
* **App icon**: a bass drum seen from the front with two crossed drumsticks (`DrumAid/Assets.xcassets/AppIcon.appiconset`,
  drawn by `tools/make_app_icon.py`; `ASSETCATALOG_COMPILER_APPICON_NAME` is in project.yml so a regen keeps it).
* **Metronome and transcription are now truly independent**: the metronome row's `-beat/+beat` moves only the high beep (the
  accent): `Song.accentBeatShift`, `PlayerEngine.shiftMetronomeAccent`, and `scheduleClicks` picks the accent by
  `BeatTools.accentLabel`. The bar lines, bar numbers and the transcription display stay where they are; the ms slider still
  shifts the whole grid in time. The readout shows e.g. `+1 beat  +12 ms`; the row's `0` resets grid and accent
  (`resetMetronomeTiming`). A bronze dot above the accented beat in the Study grid shows where the high beep falls.
  Re-detecting beats, Reset all alignment and a fresh analysis clear the accent shift. Tests: `AccentLabelTests`.
  (Before v17 the metronome `-beat/+beat` re-labelled the downbeat, which moved the bar lines and the notes' placement;
  that is still what "Beat 1 = here" does.)

### v18
* **Loop selection defaults to 8 bars**: press and hold a bar (Study grid or notation) and `LoopSelection.defaultBars` (8) bars
  starting at the pressed bar are highlighted right away; dragging adjusts the range exactly (any size, fewer included), and
  releasing without dragging loops those 8 bars. The default is clamped near the end of the song; the autoscroll during the drag
  follows the same rule (`LoopSelectionDriver.applyDraft`). The hint line was updated.
* **Player page**: the big bar counter and the draggable "next four bars" strip (`BarLane`, snap picker, `laneSnapKey`) are gone.
  In their place: a small bar-counter row (number in the note colour + beat dots) and the **current and next bar as full Study
  rows** - `StudyBarRow` reused verbatim, so same looks and same taps (header/top = note editor, grid = jump to the bar, loop
  shading included). During the count-in bars 1-2 show; near the end of the song the second slot is a placeholder. The timeline
  (flags + density scrubber) remains the whole-song navigation.

### v19
* **Player page rearranged**: the whole-song timeline (flags + density scrubber) is now the top card; below it a second card
  with the beat dots, a **Grid | Notation picker** (`playerShowsNotation`) and the current + next bar - Grid rows as before, or
  the same two bars as **one line of notation** (`NotationPairView`: same painter, taps - top area = note editor, rest = jump -
  playhead and loop shading as Study). The big bar counter is gone (the rows carry the bar numbers). The stem mixer stays at the bottom.
* **Transcription -beat/+beat no longer shifts the hits against the audio.** Those buttons moved to the Align panel's
  **Downbeat** row (next to "Beat 1 = here"): `-beat/+beat` choose which beat is *shown* as "1" - bar lines, bar numbers, the
  notes' place in the bars, the loops' content and the drawn playhead follow, while every audio timing (hit times, hit ticks,
  clicks) stays put. That is the fix for a song whose upbeat is drawn as beat 1 but really is beat 3. The high beep follows the
  new downbeat unless the metronome row has its own accent shift. The Transcription row keeps its fine ms slider
  (`hitOffsetMs`); a stored whole-beat hit shift (`hitBeatShift`) still applies to songs that have one, but has no buttons now.

### v20
* **Align panel**: the Downbeat row is gone ("Beat 1 = here" / "Bar 1 = here" removed at the user's request). The view-only
  downbeat step moved onto the **Transcription timing** slider: its `-beat/+beat` choose which beat is shown as "1" (bar lines,
  bar numbers, note slots, loops and the drawn playhead follow; every audio timing stays put); greyed out without detected beats.
* **Player bars area**: shows **three bars** when the card is wide enough (~300 pt up: most phones in portrait, the iPad), two
  below that. Only the first bar draws the lane legend (`StudyGrid.laneLabels`; the others use a narrow gutter), which is what
  makes three fit. Empty slots past the end of the song are placeholders.
* **Player notation mode** follows the same count (`NotationPairView.barsInView`; the staff space scales with it - on a phone
  three bars clamp the space to its floor of 5, so dense bars get tighter).
* Kick lane label renamed **KD → BD** (`DrumClass.shortNames`; display and transcription log only).
* Play-lag triage (user-reported, startup only): diffed against `DrumAid-v16.zip` - the audio path (PlayerEngine transport/start/
  preload/scheduling, `PlaybackTiming`/`MediaSchedule`) is unchanged since v16; closed by the user ("more responsive now").

### v21
* **Player**: always exactly **three bars** (Grid rows or the notation line) - the adaptive measured 2-or-3 of v20 is gone
  (user decision). Past the end of the song the extra slots are placeholders with a fixed height (`studyRowPlaceholderHeight`;
  a flexible frame would collapse under the page ScrollView's indefinite proposal - the v19 trap).
* **Study grid**: **two bars side by side** per row instead of one full-width bar; the first of a pair carries the lane legend,
  the second a narrow gutter. The loop-drag hit-test now requires the point inside a bar's frame in BOTH axes (`insetBy(dx: 2,
  dy: 3)` - dx stays under half the 6 pt column gap), because paired bars share a y-band. Per-bar `.id`s keep follow-scroll
  working. Beat area per bar drops to ~150 pt on a phone - dense 16th bars get tight.
* **Study notation**: **three bars per line at every width** - `NotationListView` pins `perSystem = 3` with the staff space
  from the plan formula pinned at 3 (clamped 5...11, same math as the Player's pair view); on a phone the floor of 5 applies.
