# DrumAid – handoff for a new chat

Give the next chat: this file + the latest zip (DrumAid-v16.zip). Start with: "Read HANDOFF.md, then continue the triage / Phase 3." (Phase 1 is built, see section 9; first look at the Playback log numbers if the user has them.)
Work area by area, open only the files that are needed, and paste build errors verbatim.

## 1. What the app is
iOS practice app for drummers (free, proof of principle). Import an mp3 -> separate stems (drums, bass, other, vocals) on device ->
detect beats / bars / meter -> transcribe the drum stem (kick, snare, toms, hi-hat, cymbals). Practice with per-stem levels,
slow-down without pitch change, a metronome that follows the detected beats, bar numbers, coloured notes/flags on bars,
a Study page showing the drums per bar (to become real musical notation), MIDI export.

## 2. User and environment
Kees, Rotterdam. MacBook M1, macOS 27.2.1, Xcode 27.2, iPhone (iPhone17,5) on iOS 27, deployment target 17, iPhone only, portrait.
Writes Dutch or English: reply in the language of the latest message. Not using Bluetooth (speaker/wired). The metronome must tick also in silent parts of a song (answer to the Phase 3 question: yes, default on). Preferences: plan before big development ("don't act yet"
means do not build); say plainly what is verified and what is not; "no comment = I agree"; licences are not a concern for the PoC.
Builds with XcodeGen (`./setup.sh`, `./build.sh open|test|regen|team`). Signing team + bundle id live in `local.xcconfig` (signing.sh).

## 3. Sandbox facts for the assistant (the chat environment)
* No Swift compiler: Swift cannot be compiled or run. Verify logic with Python mirrors in `tools/`, with unit tests the user runs
  (`./build.sh test`), and structurally (brace balance, symbol cross-checks). Say so every time.
* Network: github.com (clone, raw), pypi, conda.anaconda.org work; huggingface and download.swift.org do not.
* Python env recipe: micromamba binary from github.com/mamba-org/micromamba-releases; `micromamba create -n adtof -c conda-forge
  python=3.11 numpy=1.26.4 "pytorch=2.4.*=cpu*" scipy`; pip in it: matplotlib fonttools mido coremltools==8.3.0 librosa pretty_midi;
  `pip install --no-deps` the ADTOF-PyTorch repo (github.com/xavriley/ADTOF-pytorch). Run long jobs with `setsid nohup`.
* 1 CPU, 3 GB RAM, ~10 GB disk.

## 4. Architecture / file map (DrumAid/)
UI (SwiftUI, dark charcoal + drum-kit colours, `Theme.swift`):
* `ContentView` root: 4 top tabs Favourites / Player / Study / Settings + `DockHost` (dock under Player and Study).
* `AppModel` owns `SongStore`, `PlayerEngine`, `ProcessingQueue`; import, open, reprocess, rename, delete, beat analysis and
  transcription jobs, exports (MIDI built on demand, notes text). `noteTarget` = shared note editor state.
* `FavouritesView` (home: big plus = file picker, unprocessed songs greyed + Process button, percentage while running, title opens
  Player, chevron = `SongOptionsView`), `PlayerView` (counter, beat dots, draggable snapping `BarLane`, `TimelineBar` with flags +
  `DensityScrubber`, stem mixer), `StudyView` (per-bar drum grid `StudyGrid`, `BeatGridPanel` "Align", note editor), `DockView`
  (restart, rewind/ff hold, play, BPM chip -> tempo/metronome panel, quick-note flag panel, reserved repeat button),
  `NoteEditor` (colour + presets), `SettingsView` (+ `ProcessingLogView`), `FlagColor` (+ `NotePreset`).
Engine / pipeline:
* `PlayerEngine`: AVAudioEngine; 4 stem players -> stem mixer -> AVAudioUnitTimePitch -> main mixer; click player and hit-tick
  player straight to main mixer. Position comes from a host-clock anchor (anchorHost/anchorPos/anchorRate), not from the nodes.
  Clicks are scheduled on the same clock from the beat list. Audio session is activated off the main thread (iOS 27
  `activate(options:completionHandler:)`, older: setActive on a queue). Stems are scheduled on `prepQueue` and kept ready.
* `ProcessingQueue`: one song at a time: StemSeparator (HTDemucs Core ML) -> BeatAnalysisRunner -> TranscriptionRunner, in a `_work`
  folder, replaces old results only on success; deletes the source audio afterwards unless Settings > Keep source audio.
* `StemSeparator` (+`StemConfig`: constants, `AppSettings` keys, OutputFormat, ComputeChoice). CPU only (GPU crashed the app).
* `TranscriptionRunner`: ADTOF Core ML, input [1,T,84,1] (T read from the model, shipped model T=400), output name is auto (var_230).
Core/ (pure Foundation, compiled into the test target): `BeatAnalyzer` (FFT flux -> local tempo -> DP beat tracking -> meter/downbeat),
`BeatTools` (Beat, BeatGrid, relabel/double/halve, BeatAlignment, BarSnap, BarMap, NotesExport), `DrumTranscriber` (front-end,
chunk merge, peak picking, density, DrumHit/DrumClass), `MIDIWriter` (format 0, GM drums, tempo map following beats), `Song`
(Song, SongNote, DrumTranscription, SongStore).
Tests/: BeatAnalyzerTests, DrumTranscriberTests (incl. Core ML vs PyTorch parity), LibraryTests, TestSupport, TestData/ (synthetic wavs,
golden json). tools/: Python reference implementations + synthetic song generators + experiments + `notation_mock.py`.
ModelSources/ADTOF.mlpackage (400 frames, FLOAT32), compiled by setup.sh to Models/adtof.mlmodelc; HTDemucs from Hugging Face
(slaughters85j/htdemucs-coreml) is downloaded + compiled by setup.sh.

## 5. Data on disk and settings
Documents/Songs/<uuid>/: stems `drums|bass|other|vocals.m4a`(or .wav), `meta.json` (Song), `notes.json` (SongNote: time-anchored,
colorName), `drums.json` (raw ADTOF hits, no offsets applied), optional `source.<ext>`.
Song fields: title, duration, stemFiles, bpm, beatOffset, beatsPerBar, detectedBeats[{time,beatInBar}], ternary, barShift, analysisSummary,
hitCount, sourceFile, playbackRate (per song, remembered), hitOffsetMs (per-song transcription nudge).
UserDefaults keys in `AppSettings` (format, compute, metronome volume/offset, flag colour default yellow, jump run-up, autoTranscribe,
timeline style, metronomeOn remembered, laneSnap, global hitOffsetMs default +7, keepSource default false).

## 6. Pipelines and measured numbers (synthetic drums only; no real-music test yet)
* Stems: HTDemucs, 7.8 s chunks, 25 % overlap, ~3x realtime on the iPhone in CPU mode.
* Beats (Python reference of the Swift port), held-out random songs: beats F>=0.9 85 %, meter 93 %, downbeat 63 % (weak spot: 1 vs 3 in
  kick/snare grooves). Tempo octave errors possible (x2 and /2 existed in the UI). ADTOF activations as onset source gave no gain.
* ADTOF: Swift front-end verified against the package (features 5e-7, identical peak picking). Chunk length matters: F vs truth full
  0.935, 100 frames 0.903, 400 frames 0.929, 800 frames 0.943. Hits sit ~6-8 ms EARLY vs true onsets on synthetic drums -> +7 ms default.
* Unverified on a device by the assistant: everything Swift. The user builds and runs it.

## 7. Behaviour decisions already made
Flags/notes: per-note colour, presets Fill red, Break purple, Stop pink, Crash orange, Half-time blue, Tempo change green, Section yellow;
default yellow; tap bar number = add/edit note; docked quick-note = one tap flag on current bar; jump run-up setting. Lane drag snaps to
bar / 4 / 8 / 16 by displayed bar numbers. Density timeline replaces the slider when transcribed. Study "Follow" on by default.
Do not keep a copy of imported audio. Notes stay in place on re-processing (time anchored). Mini notation in the Player is paused.

## 8. Open problems
* v21: layout counts per user decision. Player: fixed 3 bars (the v20 PracticeWidthKey/practiceWidth measurement is REMOVED;
  barsShown = constant 3; placeholder now fixed-height studyRowPlaceholderHeight ~110 = header + 78 grid + paddings, defined
  file-scope in StudyView.swift and shared). Study grid: barList renders PAIRS (HStack of two barSlots per row; per-bar .id kept
  for follow-scroll; slot 0 laneLabels, slot 1 narrow gutter; odd last bar = placeholder). Loop-drag barAt switched from the
  y-only test to point-in-frame in BOTH axes (insetBy dx:2 dy:3) - with pairs sharing a row the old test was ambiguous. Study
  notation: NotationListView pins perSystem = 3 at every width (space = clamp(width/(25*3+9), 5, 11); the plan let is gone -
  NotationLayout.plan itself still exists for other users). NOT compiled, NOT run on device. VERIFY: study pairs - loop-drag
  picks the right bar (incl. at the row seam and over the placeholder), follow-scroll lands correctly, autoscroll works; player
  shows 3 bars in both modes with full-height placeholders at the song end; notation 3/line legible on dense bars (phone floor
  space 5); odd-bar rows look right on both pages; study header/note editor untouched.
  BUGFIX (before any device run): follow died in the grid view - v21 put .id on the StudyBarRow NESTED inside the row
  HStack, which proxy.scrollTo does not reliably resolve through a lazy row; follow now targets the row itself (.id(row)
  on the direct LazyVStack child, scrollTo(newIndex/2) - the pattern NotationListView's working follow already uses).
  VERIFY: follow tracks the current bar while playing, including across pair rows.
* v20: Align panel - Downbeat row removed (Beat 1 = here / Bar 1 = here gone per user; setDownbeatHere/setBarNumberHere have no
  UI left, so barShift can no longer be changed from the app); the Transcription timing slider's -beat/+beat now do the
  view-only downbeat step (PlayerEngine.shiftDownbeat; greyed out via TimingSlider.beatButtonsEnabled for manual grids). Player
  bars area: adaptive 2-3 bars (PracticeWidthKey measures the card width; >= 300 pt -> 3); StudyGrid/StudyBarRow gained
  laneLabels (legend only on the first bar, gutter 22 -> 5 otherwise); NotationPairView takes barsInView (the space formula is
  pinned to n, floor 5). shortNames[0] KD -> BD (display/log only; tools/notation_mock.py still prints KD - prototype only).
  Play-lag report (startup only): the zip-diff vs v16 proved the audio path unchanged (only the accent additions in
  scheduleClicks); user says it is more responsive now - closed. NOT compiled, NOT run on device. VERIFY: the player shows 3
  bars with ONE legend (phone + iPad), notation 3 bars legible (dense 16ths?), placeholders at the song end, taps work in both
  modes; Align: Transcription -beat/+beat steps the shown "1" while clicks/hit ticks stay static, buttons greyed for
  manual-grid songs; the kick lane reads BD; the Study page is unchanged (single labelled row).
* v19: Player rearranged + transcription -beat/+beat repurposed (user: the beat buttons must never move the hits relative to
  audio OR to the playhead - they should change which beat is SHOWN as "1"). Player: timeline card on top; middle card =
  Grid|Notation picker ("playerShowsNotation", default Grid) + beat dots + current/next bar as StudyBarRows or the new
  NotationPairView (two bars as one notation line, time signature shown, shared notationPlayheadFraction; Bravura gate like
  Study); compactCounter removed. Align: Downbeat row gained -beat/+beat wired to the RESTORED PlayerEngine.shiftDownbeat
  (view-only relabel of detectedBeats via commitDetected); TimingSlider.onBeat is now optional (transcription row hides the
  beat buttons, plain ms readout; hitValueText gone; shiftHitsByBeat has no UI left but stored hitBeatShift still applies);
  metronome row unchanged (accent). NOT compiled, NOT run on device. VERIFY: player order/picker/both modes (taps: seek +
  note editor; playhead follows; last-bar placeholder behaviour; count-in shows bars 1-2); Downbeat -beat/+beat steps the
  shown "1" without moving clicks/hit ticks (also repeated presses + wrapping; loops keep their bar indices so their CONTENT
  shifts); metronome accent follows the relabel unless accentBeatShift set; manual-grid songs show no Downbeat row (no step
  available there); a saved hitBeatShift still offsets the hits.
  BUGFIX (same build): switching the player to Notation collapsed the card - NotationPairView was a bare GeometryReader, which
  gets an indefinite height inside the page ScrollView and vanished; it now renders the height-definite NotationSystemView
  directly and measures the card width with a preference key (the BarFramesKey pattern of StudyView), first pass space = 6 until
  measured. VERIFY: the notation line appears at full height when the picker flips (phone AND iPad), no visible one-frame jump.
* v18: loop selection defaults to 8 bars (LoopSelection.defaultBars; the modifier takes barCount and clamps the default near the
  end; LoopSelectionDriver latches `moved` - while the finger stays on the anchor bar the draft keeps the 8-bar length, once it
  reaches another bar it tracks the finger exactly; release without dragging commits the default; applies to Study grid AND
  notation). Player page rebuilt: big counterButton + BarLane (next 4 bars, drag-to-jump, snap picker; laneSnapKey removed from
  AppSettings) replaced by a compact counter row + the current and next bar as StudyBarRow reuses (header tap = note editor,
  grid tap = seek, loop shading; count-in shows bars 1-2; last bar gets a placeholder in the second slot). NOT compiled, NOT run
  on a device. VERIFY: press-and-hold shows an 8-bar draft immediately and drag adjusts both directions (also via autoscroll);
  release-without-drag = 8-bar loop; clamping at the song end; the player's two half-width rows look right (headers were designed
  for full width - cramped?), the placeholder matches the row height, the counter/rows follow playback; note editing via header
  tap opens the editor panel in the player card.
* v17: app icon (bass drum front view + crossed sticks: tools/make_app_icon.py -> DrumAid/Assets.xcassets/AppIcon.appiconset,
  ASSETCATALOG_COMPILER_APPICON_NAME added to project.yml; NOT built here - user runs ./build.sh regen + build). Metronome /
  transcription separation (user wanted them truly independent): the metronome -beat/+beat now moves only the high beep
  (Song.accentBeatShift, BeatTools.accentLabel, PlayerEngine.shiftMetronomeAccent; scheduleClicks picks the accent by label),
  the bar grid, bar numbers and the transcription stay put; the metronome row's 0 = resetMetronomeTiming (grid ms + accent);
  bronze dot on the accented beat in the Study grid (StudyGrid.accentSlot); Reset all alignment and BeatAnalysisRunner.apply
  clear accentBeatShift; tests: AccentLabelTests in Tests/BeatAnalyzerTests.swift. NOT compiled. The old behaviour (relabel
  the downbeat => bars + notes move) survives as "Beat 1 = here" / setDownbeatHere. VERIFY on device: -beat/+beat moves the
  high beep while the Study notes and bar numbers stay; the bronze accent dot; the 0 button; re-detect clears the accent;
  the icon on the home screen.
* v16 (user: loop works well): loop selection from anywhere on a bar (beat-1 long-press removed from the grid), autoscroll during the drag + a scroll handle on the right edge (iOS 18 ScrollPosition, deployment target 18), hint line for the gesture, notation staff stretched vertically 1.3x with a tighter band above (user: staff was cramped, empty space above), notation size / bars per line follow the width, iPad enabled (device family 1,2, all orientations on iPad, width limit 760 pt for Favourites/Player/Settings/dock). NOT compiled, NOT run on a device or iPad. Ask the user to run `./build.sh regen` and try the iPad simulator. Possible next: handles to adjust a loop, loop count / count-in, a different way to set 'beat 1 here' in the grid if missed, dense-bar handling in the notation, the benchmark on real mp3s.
* v15 = section repeat built (NOT compiled / NOT run on a device): selection by press-and-hold on the TOP LINE of a bar then drag over bars (Grid and Notation; LoopSelection.swift, preference-key bar frames in the grid, fixed row heights in the notation), engine loop state (LoopRegion, loopEnabled, activeLoop, setLoop/clearLoop/toggleLoop, per-song loopStartBar/loopEndBar), stems = first pass + in-memory looping buffer (.loops, <= 60 s), clicks/ticks via MediaSchedule.plan(loop:), position wraps through LoopMap. VERIFY: gapless wrap (listen), whether the long-press+drag fights with scrolling, the click/tick alignment at the wrap, position display at the wrap, restart gap when setting a loop while playing. Not done: auto-scroll while dragging, handles, loop count.
* v14.1: user verified v14 on the test track: metronome exact on the beat, follows speed changes, grid exact on the beat, playhead right. Remarks: the click sound speeds up / slows down with the speed (it goes through the stretch unit) -> pre-compressed click/tick buffers per speed (ClickSynth); Follow in the grid view left the previous bar on top -> now the current bar at the top. The user clarified 'loopback' = an in-app benchmark of the time between the theoretical app clock and arrival at the audio output (no microphone); not built: the OS-reported chain (stretch latency + session outputLatency + IO buffer) is what the drawn playhead uses and it looks right.
* v14 = ARCHITECTURE CHANGE after the user's v13 log (route Speaker 48 kHz, IO 21.3 ms, out 15.4 ms; test song needed -175 ms metronome / -163..-175 transcription with Audio delay 199): the click and the hit ticks now go through the same path as the stems (connected to stemMixer, started on the same host time, scheduled at sample frames on the shared media timeline via Core MediaSchedule.plan) so no calibration exists any more; the clock only drives the drawn playhead (+ session outputLatency + stretch latency + Playhead delay setting, default 0); old Audio delay setting removed. The user's worry (chasing offsets that differ per device / route) was the reason. VERIFY ON DEVICE: sync test song after Reset all alignment: click and thump together at 100 % and at slow speeds; sample-time scheduling on a player started with play(at:); click sound after the stretch unit; playhead vs sound. A microphone loopback was considered and not needed: both paths share the speaker and the same mic, so only the click-vs-music offset mattered, which is now zero by construction.
* v13 (user feedback on v12, which built and ran): notation counting line removed; hand rests only when neither voice plays in a beat; taps on the clef area select the first bar; bigger + icons; bar 1 starts at t = 0 with a pick-up bar (BeatTools.barLayout, covering stops at t >= 0); Player scrubbing updates bar numbers / upcoming bars live. TIMING QUESTION OPEN: after v10 the user needs about -169 ms (metronome) and -161/-164 ms (transcription) on both the sync test song and the benchmark mp3 although the audio path code is identical to v10 (diff checked): suspects = per-song offsets stored before the global Audio delay (199 ms) existed (they stack), the output route / IO buffer (see the first line of the playback log), or the Audio delay setting itself. v13 logs 'settings in effect' at every start. Procedure given: Reset all alignment, re-measure on the sync test song; if it still needs -169, set Audio delay to 199-169 = 30 ms. LOOP / REPEAT SECTION: user wants an effective way to select an area (snapped to whole bars) in Grid and Notation views; design proposed (long-press a bar + drag across bars, handles, dock repeat button toggles the loop), seamless looping needs the players to schedule the loop region back-to-back; waiting for the user's choice before building.
* v12 = Phase 4 notation implemented (NOT compiled, NOT seen on a device): Core/DrumNotation.swift (+tests, +tools/notation_reference.py), NotationGlyphs.swift (Bravura outlines, Resources/Bravura.otf), NotationView.swift (painter + list), Study Grid|Notation picker. Geometry checked with tools/notation_swift_mirror.py (Python render of the same constants). User approved the look (previews) and notehead-left-edge placement. To verify on device: font loads (else Study shows a message), glyph baseline/size, tap behaviour (staff = seek, top area = note editor), scroll following, dense 16th bars (tight at phone width: consider 1 bar per line when a bar has many slots), playhead mapping. Next candidates: whole-bar rest for silent bars, ties/dots, bigger notation on landscape, per-bar edit of hits, the Python benchmark on real mp3s, bass-stem downbeat cue, section repeat, per-song stem mix memory.
* v11 done: hit offset default +13; tap measurement removed; Phase 3 full timeline (BeatTools.covering, beatPrefix, bar 1 = bar containing t=0, clicks in silence). Timing is verified by the user on the test song and an own mp3 (metronome, playhead, transcription, all tempo settings). NEXT = Phase 4 notation. Plan agreed with the user: (1) quantiser in Core (16th or triplet grid per bar, two voices, durations, rests, beams) with tests + Python mirror (tools/notation_mock.py has the prototype: quantise/Engraver); (2) rules: flams/double hits per slot, weak-hit threshold, feet rests hidden; (3) drawing layer: Bravura OTF bundled (tools/get_bravura.sh, setup.sh must fetch it, UIAppFonts), 2 bars per line, counting line, coloured flag labels, playhead, ALL NOTEHEADS WHITE, tap bar = seek; (4) Study switch Grid | Notation, same hit/metronome offsets; (5) verify with Python previews first. The preview images (tools/notation_preview.py) were made and shown to the user for approval BEFORE the Swift side is started. Noteheads: left edge at the onset (engraving standard) vs the Study grid which centres hits on the line.
* v10 (user's decisions): stretch always active (bypass removed); global Audio delay setting (default 199 ms = user's sync-test measurement with stretch, applied to the clock); transcription -beat/+beat store `hitBeatShift` (beats) next to the fine slider (`hitOffsetMs`), so the slider range stays +-1 beat. User data before v10: test song 100 % bypass grid +214/trans +228; 95 % and 103 % stretch grid +199/trans +213; own song 136 bpm 100 % bypass: metronome 0 ms (+ '1 -beat'), transcription about -862/+892 (about 2 beats); 95 %/130 bpm and 102 %/139 bpm: metronome -164 ms, transcription 740. CAVEAT: alignment by ear is only defined modulo one beat (-164 at 130 bpm = +297 at 130 bpm), so real-song numbers cannot be compared directly with the test song. Python check: analyzer bias on synthetic grooves -2..0 ms (tools/evaluate.py). Next: user re-measures on the test song (metronome slider should read about 0 now, transcription about +14), then on a real song; the per-song residual on real songs is the beat-detection / transcription bias on real audio, to be folded into the analyzer if it is consistent across songs. Bigger option (not started): own render path (AVAudioSourceNode + SoundTouch/Rubber Band) so the stretch latency is exactly known.
* v9.1: user rejected the v9 Align rows (beat buttons only): wants for BOTH 'Metronome timing' and 'Transcription timing' a ms slider (+-500 ms at 120 BPM, assumed = one beat of the song) with -beat / +beat buttons at the left and right ends. Built: per-song `metronomeOffsetMs` (Song) applied in rebuildBeats and in AppModel.beats(of:), `TimingSlider` in BeatGridPanel.swift. The Click timing setting in Settings stays as global audio-path calibration.
* v9 = Phase 2 built (Align panel: 'Metronome timing' -beat/+beat, 'Transcription timing' -beat/-3/+3/+beat/0, header 'hits +X ms'; x2 and /2 in the dock tempo panel; Study grid yellow dot above each bar's first beat; long-press a beat = Beat 1 here). Deviations from the plan text: no '0' button for the metronome row (there is no stored shift to reset; Reset all alignment re-detects), the hit-ticks toggle moved to Settings > Alignment & timing (needed for triage), 'one beat' was assumed for 'hele maat'. Not compiled.
* TRIAGE RESULTS so far (sync test song, v8.4, speaker): at 100 % (stretch bypassed) the user needed grid -40 ms to line the click up with the thump, the same at 95 % with the stretch unit in the path (so the stretch unit's latency is accounted for; the earlier tap numbers were wrong). Hits lined up at total +22 ms (+7 default). Unknown: his Click timing setting at that time (the click offset also applies to clicks only, not to hit ticks), so -40 may be relative to a non-zero setting. Next: Reset all alignment, re-measure on the sync test song (hits now show 0 ms for exact hits), note Click timing (global) needed for the click and the Transcription timing needed for the ticks, then a real song (difference = beat detection), then 97 % again.
* TRIAGE (user's plan, agreed): find out where click-vs-music offset comes from step by step. User data: at 97 % (stretch in path) he aligned the transcription hits with +250 ms, at 100 % (bypassed) with -70 ms. v8.4 adds 'Create sync test song' (exact beats + hits, no analysis) to measure the engine alone: (1) 100 %, metronome vs thump, adjust Click timing until they coincide and note the ms; (2) hit ticks on; (3) a real song; (4) 97 %. Only then reintroduce transcription / stretch. Idea for the stretch step: render the stretched stems offline (AVAudioEngine manual rendering, impulse-calibrated, then positions are exactly t/rate) instead of the real-time unit.
* v8.1/v8.2 device logs (speaker, 48 kHz, IO buffer 21 ms): the onset tap BEHIND the time-stretch unit read 0.8-1.2 s later than the tap in front of it, also with the unit bypassed, so that measurement is unreliable; v8.2 compensated it and the clicks then waited for the music. v8.3: no automatic compensation, taps are an optional diagnostic (default off). The tap in front of the unit matched the players' own counter. Still unknown: the real press->audible time and click/music lock by ear (judge with taps off, 100 % bypass on/off, and at other speeds); if a physical measure is needed, a microphone loopback test is the only trustworthy one. User also reports the metronome still misses the downbeat (the accent is not on beat 1): that is Phase 2 (shift by one beat, 'Beat 1 here' on any beat), downbeat detection is the known weak spot (63 %, 1 vs 3).
* v8 device log (speaker, rate 0.94): preload OK (4 s in 72 ms), players 29 ms late (applied), press->audible 628 ms, 443 ms unexplained (not compensated), frame counter follows the music (media domain), drift +16 ppm / 0.1 ms. So the remaining delay sits between the players and the stretch unit output; v8.1 adds a `split:` log line (tap before the stretch unit) to locate it. Next: get that log at rate 1.00 and 0.94, from 0:00 and from mid-song, and ask whether the clicks are ~0.4 s ahead of the drums.
* Music started ~1 s after pressing play (metronome instant). Phase 1 (v8) preloads the first 4 s into memory and measures the real start; NOT yet confirmed on a device. Ask the user for the Playback log (Settings > Alignment & timing > Playback log > Copy): the `start`, `players started`, `heard:` and `drift over` lines say where any remaining delay is.
* On one song the transcription looks misaligned with audio and metronome; also stems with silent intro show notes from bar 1.
* Parked: EXC_BAD_ACCESS once when opening the old "Beats, bars & tempo" group in the Player (that UI moved to Study; not reproducible).

## 9. Agreed next plan (final)
Phase 1 playback timing: DONE in v8 (unverified on device, Swift not compiled by the assistant; pure logic verified by tools/playback_timing_reference.py, tests in Tests/PlaybackTimingTests.swift). What was built: `Core/PlaybackTiming.swift` (PlaybackClock, OnsetFinder, StartMeasurement, FrameRateEstimator); PlayerEngine decodes the first 4 s of each stem to memory buffers (separate AVAudioFile, rest streams as segment), start lead 60 ms; late-start check from the players' frame counter (applied if >= 25 ms late; negative values are read-ahead and ignored); tap on the time-pitch output finds the first audible sample and compares with the first sound in the decoded head: unexplained delay 25-250 ms is built into the clock, larger is only reported; drift check every 250 ms relative to a baseline 1.5 s after start/rate change, corrected above 10 ms; playback log in Settings; 'Reset all alignment' in Settings (offsets reset + beat grids re-detected). Open uncertainties: tap and frame-counter timestamps vs the click host-time base; whether the frame counter runs in media or real time at rate != 1 (the log says: 'counter follows the music' / 'runs in real time'; drift correction is off in the latter case); a possible gap where the 4 s memory head hands over to the streamed file (listen at ~4 s). Original plan text: preload the first seconds into memory so music starts at once; derive position from what the audio nodes
actually played (not an assumption) so click and music stay locked; diagnostic log of measured start latency and drift; a
"reset all alignment" button. Re-judge alignment after this.
Phase 2 Align panel: rows named "Metronome timing" (beat grid: bar lines + click) and "Transcription timing" (hits).
 Metronome timing: no ms nudge, only shift by one beat earlier/later (fixes which beat is "1") and 0. Transcription timing: -beat, -3 ms,
 +3 ms, +beat, 0 ("one beat" is the assumed meaning of the user's "hele maat"; confirm). Header line keeps the ms readout; all other
 subtext removed; remove hit ticks, detection buttons, bar-line buttons (their job is the beat shift), the Move buttons and x2 and /2
 from this panel. Keep the downbeat buttons, and allow "Beat 1 here" on ANY beat, not only each 4th bar (long-press a beat in the grid).
 Tempo x2 and /2 move to the dock's metronome panel and must not change the transcription. In Study draw a yellow dot above each bar's
 first beat (like the Player's beat-1 dot) so metronome nudges give visual feedback.
Phase 3 full timeline: bar 1 = start of the song; extend the beat grid backwards (whole bars at the detected tempo) to t=0 so a silent intro
 shows as empty bars and the drum entry lands where it really is. The metronome clicks in that intro (user confirmed). Today clicks only exist where the beat list has beats (nothing before the first / after the last detected beat); how the tracker behaves in long silences is not checked.
Phase 4 notation in Study: switch Grid | Notation, style of `tools` image notation_44_phone (Bravura font, 2 bars per line, counting line,
 coloured flag labels on top, vertical playhead), but ALL NOTEHEADS WHITE. Quantiser (16th or triplet grid) + tests first, then font + drawing
 layer. Feet rests hidden. Known weakness: quiet hi-hats are missed by ADTOF.
Later: Python benchmark study for real mp3s (more models: adtof_plus_drum_transcription, madmom, Beat This!), bass-stem cue for
 downbeats, section repeat (dock button reserved, disabled), per-song stem mix memory.
