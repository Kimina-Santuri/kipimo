# Kipimo

Kimina's own meter bar for Ableton Live (idea from masterbar.app; own code and look, nothing copied). Native macOS
app (SwiftPM, macOS 14.2+ for Core Audio process taps). Swahili *kipimo* = measure.

## Layout

- `Sources/KipimoCore`: the meters, no UI. `Loudness.swift` (BS.1770-4 K-weighting for any rate, momentary 400 ms,
  short-term 3 s, gated integrated, LRA per EBU Tech 3342), `TruePeak.swift` (8× polyphase Kaiser sinc to 48 kHz, 4× to 96 kHz,
  2× above, centred on input samples), `Stereo.swift` (correlation/width/balance overall + 4 LR4 bands at 150 Hz,
  1.5 kHz, 7 kHz; VU ballistics), `Spectrum.swift` (vDSP FFT 8192/16384, Hann, 256 log points, tilt, release),
  `Analyzer.swift` (feeds all, `snapshot()` under a lock), `SelfTest.swift` (EBU 3341/3342 cases synthesised).
- `Sources/KipimoRing`: C lock-free SPSC ring (IOProc → analysis thread, no allocation on the audio side).
- `Sources/KipimoApp`: `Capture.swift` (process tap on Live = bundle id `com.ableton.live*`, or any app, or all
  sound; private tap-only aggregate device; rebuilds every 2 s check when processes or format change),
  `Modules.swift` (Loudness, VU, Spectrum, Spectrogram, Stereo, Correlation, Scope), `Bar.swift` (panel + layout), `LiveDock.swift`
  (Accessibility: bar above Live's main window, pushes Live down when there's no room, gives it back on quit or
  Floating), `main.swift` (app, menu bar item, settings), `Settings.swift` (UserDefaults `ke.co.kimina.kipimo`, theme).
- `Sources/kipimo`: CLI. `kipimo selftest`, `kipimo analyze FILE`, `kipimo icon PNG`.

## Build and test

- `./scripts/build.sh [--install]` → build/Kipimo.app (signed with "Kilele Local Signing" so the audio-recording
  and Accessibility permissions survive rebuilds).
- `.build/release/kipimo selftest` must pass (all EBU cases at 44.1/48/96 kHz, true peak, VU, stereo, spectrum).
- **Never play audio for testing.** Use `--file PATH` to feed the app silently, or the core selftests.
  Do not use afplay/process-tap probe playback: the probe can quit before playback ends.
  Preserve the user's defaults and restore any temporary test changes.
- Drawing: static parts drawn once per resize/theme/setting; moving parts are CAShapeLayer/CATextLayer. Redrawing
  everything with Core Graphics at 30 fps cost ~35 % CPU; layers ~6.5 % (of which ~4 % is the analysis thread).

## History

### 2026-11-29: v0.1.0 built
The user asked for "multimeters for Ableton like masterbar.app" and chose a bar app with Loudness, Spectrum,
Stereo/phase and VU + scope.
- Verified: selftest all pass (integrated −23.0 ±0.03 on EBU cases, LRA exact, true peak within 0.06 dB after
  centring the oversampling grid; Hann scalloping noted for the spectrum, up to 1.4 dB low between bins).
  Muted process-tap capture of a −23 dBFS tone read M/S/I −23.0, TP −23.0 (needed 50 ms true-peak hold-off when
  a tap starts mid-sound, otherwise the jump read +0.6 dB), VU −23.0, correlation 1.00. A synthetic drum/pad loop
  read the same live as from the file (−16.2 LUFS, −2.9 dBTP). Screenshots of the Kipimo window only, dark mode.
  CPU 6.5 % at 30 fps while metering, 4.9 % with the bar hidden.
- NOT verified: anything with Live itself (Live wasn't running): docking to Live's window, pushing/restoring its
  height, full-screen Live, second window; the Accessibility prompt flow; light mode; "Open at login"; other apps
  in "Listen to"; sample-rate change while running; long sessions (integrated over an hour).
- Not done (ideas for later): beat-synced scope (needs Live's tempo: Link or a Remote Script), reference track
  overlay, loudness history across the song with locators, recorder, Windows. Analysis thread could drop from 4 %
  (true-peak filter uses nested Swift arrays).

## 2026-11-30: v0.2 work: Live's colours and a precision pass

User feedback on v0.1.0 (tried with Live): "looks good and goes well with Ableton", but the meters felt less precise than
MasterBar and maybe missing things; wants the colours to follow Live's theme.

Changed:
- **Live's theme** (`LiveTheme.swift`): reads the theme file name from Live's binary `Preferences.cfg` (length-prefixed
  UTF-16 string matching a `.ask` file in the app's `App-Resources/Themes` or `User Library/Themes`), parses the `.ask` XML.
  Mapping: bar = SurfaceBackground, panels = RetroDisplayBackground, text = RetroDisplayTitle, scale text =
  RetroDisplayScaleText, grid = RetroDisplayBackgroundLine, lines = RetroDisplayForeground/2, ok/warn/over =
  StandardVuMeter colours. Re-checked every 2 s (file date) and when an app launches. Menu → Colours (Follow Live / Kipimo).
  Live writes Preferences.cfg **only when it quits**, so a theme change shows after Live restarts. The "follow macOS"
  byte (second byte after the name) is a guess, not verified.
- True peak 8× up to 48 kHz (4× to 96k, 2× above), flat buffers; tests tightened (±0.05 at fs/4).
- Loudness: PSR (true peak of the last 3 s − short-term), sample-peak max, ±LU vs target, integrated line over the
  history, dB scale beside the bars, ceiling mark, units; more targets (−13, −10, −6), ceilings −2…+2, Peak release.
- VU: every-dB ticks, numeric L/R readout, Channel (L|R or Mid), 0 VU −20…−8, Peak light −6/−3/0/off (lit 1 s).
- Spectrum: 10 Hz to 22 kHz (or Full), 384 points, dB and Hz scales with minor lines, Speed (slow/normal/fast), Range
  (60/84/108 dB), Average line (~1 s, on by default), Peak line (2 s hold), hover shows cents.
- Stereo: per-band and overall ("All") correlation values, Scale Auto/Absolute with −6/−12/−24 dBFS rings, denser figure.
- Scope: −6 dB guides, visible peak in dBFS.
- `--file PATH`: **silent test mode**, feeds a file into the meters at real time, plays nothing. Use this, never
  `afplay` + `--probe-pid`: on 2026-11-30 the probe quit before the 40 s loop ended and the rest played out loud.

Verified: selftest all pass (incl. new PSR, VU mid, sample peak checks); `--file loop.wav` reads −16.2 LUFS / −2.9 dBTP
(same as before); theme detected as "Default Dark Cool Medium"; screenshot of the bar window looks right.
Not verified: light Live themes and third-party themes on screen, theme change after a Live restart, follow-macOS mode,
CPU after the changes, the new menus clicked through.

### 2026-11-30 (later): spectrum fills its panel
User: "it's good now", but the spectrum should fill the whole panel, with the readings optional. Default now draws the
curve edge to edge (no title, no dB/Hz labels; faint grid kept; small L/R or M/S key when two lines show; hover readout
still works). Right-click → "Show scales and labels" (`spectrumScales`) brings back the labelled layout. All modules'
moving layers are now masked to the rounded panel. Verified by silent `--file` screenshots (sum, L/R, M/S).
Lesson: test runs that change settings must restore the user's own values (the user's M/S choice was briefly reset).

### 2026-11-30 (later): stereo fills its panel too
User: "Do the same for the stereo imager". Default now: the figure fills the whole panel (no title, bars or text; axes,
L/R marks and the absolute-scale rings stay), panel 190 px wide. Right-click → "Show band meters and readings"
(`stereoMeters`) brings back the bars and values (290 px). Figure scales to the shorter side of its box. Verified by a
silent `--file` screenshot; user defaults diffed before/after the test (unchanged).

### 2026-11-30 (later): loudness rows, resonances, spectrogram, polar stereo, DJ waveform
User asked: a cooler stereo visualizer; loudness as "four parallel rows of various measurements"; the spectrum should
highlight resonant frequencies; a spectrogram; the waveform coloured like rekordbox/DJ software (transients, low end).
- Loudness: four horizontal bars on one −42…0 dB scale: M, S, I, TP (target mark on the loudness rows, ceiling on TP,
  white tick = highest since reset). LRA, PSR, PK and ±LU vs target on the header line. The 60 s history is gone
  (could return as its own "Loudness history" module).
- Spectrum: "Highlight resonances" (on by default): on the averaged curve, local peaks ≥ 5 dB above the mean of the
  ±1/3 octave around them, 30 Hz–16 kHz, strongest 4, at least 1/2 octave apart, ring + "Hz note" label (close labels
  step up). On the test loop it marks the two synth notes, 221 Hz A2 and 330 Hz E3.
- Spectrogram (new module, flexible width, fills its panel): one column per analyser frame (Speed: every 1/2/4),
  newest right, colour map from the theme (panel → second colour → main colour → warning → white), floor..−15 dB.
- Stereo: Polar view by default (half circle, mono straight up, lifted 48 dB distance), Lissajous kept; colour by band
  (Low/Mid/High/Air from LR4 band-split samples, every 4th sample, 512 per band); drawn as a fading "phosphor" bitmap
  (Trails long/normal/short) instead of shape layers.
- Scope: "DJ colours" (default): per column peak of lows (<150 Hz), mids (to 1.5 kHz), highs (above) drawn over each
  other, lows at the back; bitmap at screen resolution. Band colours = theme second colour / main colour / text.
- CPU (1800 px floating bar, silent `--file`): 18.8 % after adding everything → 12.1 % after the phosphor bitmap
  (analysis alone 5.4 %; the stereo figure as thousands of shape-layer dots was the cost).
Verified: selftest passes; silent screenshots; user defaults diffed unchanged after every test.
Not verified: with Live and real music, at small bar height, in light themes.

### 2026-11-30 (later): solid spectrum, resonance bands, DJ waveform styles
User: "almost perfect"; wanted the spectrum filled with a solid colour, resonances as darker bands, and the waveform
closer to rekordbox and CDJs.
- Spectrum: line A filled solid (92 %), edge slightly lighter. Resonances: a faint full-height column (black 28 %)
  plus the same stretch of the filled curve in a darker shade (main colour 50 % to black), at least ±5 points wide;
  labels at the top in text colour, close ones stepped.
- Waveform: Style menu: **3-band** (default; rekordbox / CDJ-3000 colours, fixed: blue 32,110,255 lows, amber
  255,160,40 mids, white highs, drawn back to front), **RGB** (classic CDJ: one envelope, colour from the band mix,
  lows red, mids green, highs blue), **Single** (theme colour, with −6 dB guides). Band levels per column are now RMS
  (sine-peak scale) instead of peak, smoothed per pixel with prefix sums over ±12 ms (lows), ±5 ms (mids), ±2 ms
  (highs); heights compressed with power 0.75; partial tip pixels for smooth edges. `scopeStyle` replaces
  `scopeBands` (old false → single).
- CPU ~5–6 % in a silent `--file` test at 1800 px (lower than the 12 % before; the earlier figure included other
  load). Selftest passes. Your defaults restored after each test (the user changed scope length to 2 s during testing;
  kept).
Not verified: real music in Live; light themes.

### 2026-11-30 (later): scope grid, resonance bands only under the curve
- Spectrum: the full-height resonance column is gone; the band is only the darker stretch of the filled curve.
- Scope: time grid that scrolls with the audio (`Snapshot.scopeEndSeconds`), line every 10/50/100/250/500 ms or 1 s by
  length, every 4th stronger; faint horizontal lines at ±50 % in the DJ styles; "grid … ms" note bottom right.
  A real beat grid needs Live's tempo and beat position (Link or a Remote Script): not done.
- Testing: the screenshot helper (`scripts/test/winid.swift`) now takes the test process's PID. Before, it could pick
  the user's own running Kipimo window (it did once: only Kipimo's window was captured, with the user's VU menu open).

### 2026-11-30 (later): Live's bars on the scope grid, glowing resonances
User: the grid isn't Live's; wants bar numbers; resonance bands should be a glowing near-white yellow that fades after
the resonance passes.
- **Live helper** (`LiveHelper/Kipimo/__init__.py`, a minimal control-surface script, Python 3, no MIDI): sends
  `{"beat","bpm","num","den","play"}` to 127.0.0.1 UDP 47811 on song-time/tempo/play changes and every
  `update_display` (~100 ms). Bundled in the app (Resources/LiveHelper); menu bar → "Live helper (bars and beats)"
  shows status and installs it to `~/Music/Ableton/User Library/Remote Scripts/Kipimo` (done once by hand on
  2026-11-30). The user must restart Live and pick "Kipimo" as a Control Surface (Settings > Link, Tempo & MIDI).
- `LiveSync.swift`: UDP listener thread; position extrapolated between messages from the tempo; "connected" = a
  message in the last 2 s.
- Scope grid (`scopeGrid`: live / seconds / off): with Live playing, bar lines (strong, numbered; every 2nd/4th
  number when crowded), beats, and 16ths when fewer than 6 beats show; right edge = Live's current beat. Otherwise the
  seconds grid with a note (Live stopped / helper not connected). Audio-vs-song-position offset not calibrated.
- Resonances: tracked over time (same one if within 4 points), glow 0→1 in 0.15 s while detected, fade over 1.5 s
  after; fill = warning colour 65 % to white, with a layer shadow glow; labels fade with it. Up to 6.
- Verified: selftest; silent `--file` test with a fake helper (`scripts/test/fakelive.py`, 124 BPM from bar 17) shows
  bars 18–21 and beat lines; glow visible. Not verified: the real helper inside Live (needs the user's Live restart
  and Control Surface choice), alignment of bar lines with the actual kicks.

### 2026-11-30 (later): window behaviour, dragging, VU at large heights, soft glow
User: helper not working; VU leaves space below at the large height; resonance glow should fade sideways; wants
draggable views and draggable height; the bar disappears when clicking away from Live and jumps onto Live's other
windows (Preferences) instead of staying on the main window.
- Helper: Live's Log.txt (Live restarted 14:50) shows no Control Surface slot set to "Kipimo" (the slots held the
  user's controllers or None). Not yet known whether "Kipimo" appears in Live's list.
- Docking: follows only Live's largest standard window (AX windows, subrole AXStandardWindow, > 300×200); dialogs and
  Settings are ignored. The bar no longer hides when another app is in front: level .normal and ordered just above
  Live's window (CGWindowList id matched by frame), so other apps cover it; .floating again when Live/Kipimo is in
  front. Not verified with real app switching.
- Height: drag the bar's bottom edge (5 px `ResizeGrip`), 80–320; dock mode re-pushes Live at the end (giveRoomBack
  + update).
- Meters: drag one sideways to reorder (`moduleOrder`); right-click → "Open in its own window" (borderless panel,
  drag to move, corner grip to resize, frame saved per meter as `frame.<module>`, list in `detached`), "Put back in
  the bar". Meter windows stack like the bar.
- VU: width follows bar height (max(180, 2·(h−24)·sin 0.9 + 32)); radius from width; hub drawn when the pivot is
  inside the box.
- Resonance glow: CAGradientLayer per slot (clear → glow → clear horizontally, 60 % feather each side) masked by the
  curve, opacity = glow.
Verified: selftest; silent screenshot at bar height 200 (VU, glow, stereo, scope). Not verified: any dragging (needs a
mouse), stacking against other apps, detached windows.

### 2026-11-30 (later): grid alignment, reorder fix
User: helper picked up (grid and BPM shown) but the grid is "completely off"; reorder didn't work.
- Reorder: beginDrag removed and re-added the dragged view, which ends AppKit's mouse tracking. Now raised with
  `layer.zPosition` instead.
- Grid: cause not yet known (constant latency between Live's song time and the tapped audio, or uneven messages).
  Added: kick measurement on the scope (low-band onsets in the visible window, circular mean of their beat phase,
  shown as "kicks ±N ms" when ≥ 3 kicks agree with R > 0.7); Scope → Grid → "Line the grid up with the kicks",
  ±10 ms nudges, reset (`gridOffsetMs`, + = grid later). Diagnostic log: `defaults write ke.co.kimina.kipimo syncLog
  -bool true` → ~/Library/Logs/Kipimo-sync.log (every helper message with arrival time, and kick measurements);
  switched on for the user's installed copy on 2026-11-30 to capture a real session (turn off when done).
- Verified with fake 120 BPM messages + the test loop: measurement steady (±2 ms over 8 readings, R = 1.00) and it
  matches the screenshot. Alignment math checked by reasoning (sign), not by an end-to-end run.

### 2026-11-30 (later): grid from a real session
Log of ~2 min playing at 122 BPM (Kipimo-sync log, since deleted): messages every 32 ms (median); positions
scatter only *downward* from a steady line (the max per 2 s window was +14.4 ms in every window) = messages leaving
late, up to ~60 ms; plus real steps in Live's position now and then (−50 ms once, then +10 ms steps). Kicks landed
+144…+184 ms after the grid (Live's song time leads the heard audio: buffers + plugin delay compensation).
- `LiveSync`: origin = highest origin over the last 1.5 s (reset on start/stop, tempo change, jump > 250 ms).
  Replayed on the log: spread within 2 s windows 0.4 ms median (p90 9.8 ms) instead of up to ~60 ms.
- Kick follower (Scope → Grid → "Follow the kicks automatically", default on): when ≥ 4 kicks agree (R > 0.85),
  the offset moves a quarter of the measured gap each third of a second (saved quietly, no redraw).
- User's offset set to 180 ms as a start. Sync log still on (turn off: `defaults delete ke.co.kimina.kipimo syncLog`).
- 2026-11-30, second session: user "it was on grid this time". Log: 250 kick readings, last 20 median +0.2 ms
  (−7.5…+8.0), offset settled at 178 ms. Sync log switched off and both log files deleted (findings are recorded here).

### 2026-11-30 (later): meter widths
User confirmed dragging meters to reorder works. Asked for width by dragging.
- 6 px `ResizeGrip(.width)` on each boundary between shown meters (not after the last): sets the left meter's width
  (`width.<module>`, 100 … 70 % of the bar); the flexible meters (spectrum, spectrogram) give or take the space; a
  dragged flexible meter becomes fixed. Right-click → "Reset width". Flexible minimum lowered to 140 when squeezing.
- Scope: before the window fills (just after start or reset), the left part now stays empty instead of repeating the
  first column as a solid block.
Verified: silent screenshot with width.loudness = 420. Not verified: dragging an edge with the mouse.

### 2026-11-30 (later): Live's locators on the scope
User: "It's perfect", asked whether the scope can show Live's markers.
- Helper: sends `{"cues": [[beat, name], …]}` (json) on cue-point list/name/time changes and every 20th
  update_display (~2 s). Updated copy put in User Library/Remote Scripts/Kipimo; Live must reload it (restart Live,
  or set the Control Surface slot to None and back to Kipimo).
- Kipimo: `LiveSync.cues` (receive buffer now 64 KB); scope draws locators in view as a 1.5 px line + flag at the top
  + name on a pill (warning colour 35 % to white), up to 6 labels; bar numbers step aside from a flag on the same line.
- Verified: silent `--file` test with fake helper messages (3 named locators, then 43): names drawn on the grid,
  no crash with many. Not verified with Live's real locators.

### 2026-11-30 (later): grid off on a different song
User: with another song the grid was "way off". Found `gridOffsetMs` at −127 (had settled at 178 on the first song):
the follower had chased something that wasn't steady against Live's grid.
- Follower now works on the total delay (offset + kick position, folded into −50…+450 ms by whole beats) and moves
  only when the last 12 readings (~4 s) agree within 20 ms (target = their median, a quarter of the way per reading).
  Otherwise, if the readings move, the note says "kicks drift against Live's grid (track not warped?)".
- Log records "kicks unclear" readings with count, R and level too. Offset put back to 178. Sync log on again.
- Verified with fake helper + test loop: same tempo → settles (kicks −0.8 ms); 121 vs 120 BPM → 49 readings flagged
  as drifting, offset unchanged. A 6-reading/25 ms window had still crept on a 1 BPM drift, hence 12/20.

### 2026-11-30 (later): second song analysed; Live's plugin delay read by the helper
Second-song log (126 BPM): no drift; total delay steady ~315 ms (12 readings within 19 ms), follower settled at 313
with kicks ~2 ms off. First song was 178 ms: the difference is plugin delay compensation (PDC), which varies per set.
Kicks on this track were hard to isolate (often only 3 clear onsets in 8 s), hence 136 "unclear" readings.
- Helper sends `{"latency", "tracks", "master", "known"}` every ~1 s: the longest track path (track devices + its
  groups' devices, or a return's devices) + master devices, summing `Device.latency_in_ms` where Live offers it
  (`known` = at least one device had it). Not yet confirmed that Live 12 exposes `latency_in_ms`.
- Kipimo: `LiveSync.latencyMs` (expires after 5 s). Offset = `gridBaseMs` + Live's latency when known (base saved the
  first time Live reports, from the current total); otherwise the old learned total. Follower, alignment and nudges
  adjust the base. Menu shows "now N ms = Live's plugins X + Y".
- Verified with fake messages: latency 100 → 237 ms moved the offset 178 → 315 at once, base 78 kept. (First
  attempt didn't move: the base was recomputed from the total each time; fixed by saving it once.)
- The user must reload the helper in Live (Control Surface slot to None and back, or restart Live). Log still on.
- Confirmed 2026-11-30: Live 12 exposes `Device.latency_in_ms`. User's two sets reported 10.7 ms and 192.5 ms
  (tracks 100.8 + master 91.6); base saved as 121 ms. User: "the grid looked good". Kicks in the 105 BPM track were
  too irregular to cross-check from the log. Sync log switched off and log files deleted.

### 2026-11-30 (later): scope holds still when Live stops
User: the scope's grid moved even when idle (the seconds grid scrolled with the silent audio). Now the scope holds its
last picture while Live is stopped (helper connected), or after 1 s of silence without the helper; "stopped" shows
bottom left. Scope menu → "Keep scrolling when Live stops" (`scopeRunsWhenStopped`, default off) restores the old
behaviour. Verified with fake helper (play 6 s, then stop): 0 changed pixels in the scope over 3 s after the stop.

### 2026-11-30: published
- GitHub: github.com/Kimina-Santuri/kipimo (public, MIT, like Kilele). README (features, install, permissions, the Live
  helper, build, privacy), LICENSE, `scripts/release.sh VERSION "notes"` (version bump, selftest, build, zip, tag,
  push, GitHub release). Test helpers moved into `scripts/test/` (winid.swift, fake*.py); AGENTS.md scrubbed of the
  user's controller list.
- Release v1.0.0: Kipimo.zip (470 KB, arm64, signed with "Kilele Local Signing" = unsigned for others, helper
  inside). Downloaded back and checked.
- Website: Tech card and Downloads entry (see the website's AGENTS.md, 2026-11-30).
- After the release: the scope note shows "0 ms" instead of "−0 ms".

## 2026-11-30: code review after KATA packaging (no app changes)

User requested a check of Kipimo after building the KATA 2.0.1 shareable pkg. Reviewed the meter core,
capture lifecycle, Live helper and grid path. No production source, installed app, Live helper, routing,
preferences, release files or audio playback changed. Worktree was clean before this review; only this
AGENTS.md was edited. Corrected the stale top-level test instruction that still suggested afplay, and
updated the top-level true-peak oversampling description to match the code.

Verification:
- All 60 existing SelfTest.runAll checks pass, across 44.1/48/96 kHz plus stereo/spectrum/VU cases.
  SwiftPM's normal invocation failed on nested sandbox setup; --disable-sandbox then reached a dsymutil
  Operation not permitted error. Fallback: compiled the unchanged KipimoCore Swift sources directly with
  swiftc -O and Accelerate, with a temporary main calling SelfTest.runAll. Log:
  /private/tmp/kipimo-review-selftest-direct.log. This tests the current source, not an old executable.
- Extra silent core probes in /private/tmp/kipimo-review; results in
  /private/tmp/kipimo-review-results.txt. No user files or app defaults used.

Confirmed issues to fix:
1. Incomplete resets (Analyzer.swift). After 0.5 s at amplitude 0.8 then resetAll, snapshot still reports
   -1.94 dB sample/true peak in the since-snapshot fields, while max sample peak is -infinity; all 2048
   vectorscope points and all 2048 band-scope points still contain old samples. After 10 ms of fresh silence,
   scopeEndSeconds reads 0.51 s: scopeColumns, partial column state, rings/positions/ticks and since-snapshot
   peaks are not fully reset. Spectrum.reset also leaves write/sinceHop counters as they were.
2. resetLoudness leaves old PSR history (tpBlock/tpBlocks), and true-peak filter history can repopulate the
   freshly cleared peak max. A loud section followed by settled quiet audio, then resetLoudness and a new
   -40 dBFS tone, gives PSR 38.06 LU while new TP max is -40.00 dBTP and S is -39.99 LUFS (PSR should be ~0).
   Reset immediately after the loud section also makes the new true-peak maximum inherit the old -1.94 dB.
3. Hard-pan balance (Stereo.swift: Averages.balance): either channel below threshold returns 0 dB, so a
   left-only signal displays 'centred' in Modules.swift. Reproduced with left sine/right zero. Distinguish
   both-silent from left-only/right-only and handle the display deliberately.
4. End-of-file true peaks (CLI analyze path): the interpolator is delayed, but the file analyser snapshots
   immediately at EOF without draining its filter. A full-scale impulse on the last stereo frame gives
   sample peak 0.0 dBFS and true peak -61.67 dBTP. Need an explicit meter finalization/drain that does not
   add synthetic silence to loudness or measured duration; also ensure true peak cannot miss input samples.
5. Long-session UI cost: every snapshot computes integrated loudness with full-history scans and LRA with
   full-history filtering/logs/sort, under the analyzer lock. A temporary benchmark of the unchanged getters
   with synthetic stored 100 ms energies measured: 600 entries (~1 min) 0.034 ms; 36,000 (~1 h) 3.685 ms;
   108,000 (~3 h) 10.639 ms per integrated+LRA read. UI asks ~30 times/sec. This is a seeded-history benchmark,
   not an observed three-hour Live run. Cache statistics at measurement cadence or maintain efficient
   running distributions; retain correct gating rather than truncating the measurement history.

Additional capture code risks (not hardware-reproduced): Capture.stop/teardown never clears the ring or
joins/cancels the analysis worker. analysisLoop runs forever, retaining self via the weak-self entry call;
startFile's feeder also runs while self exists and stop() does not stop it. Switching from silent-file mode
or between sources/formats can retain old queued samples; a surviving file feeder plus a live callback
would violate the ring's single-producer assumption. The C ring has kp_ring_clear but Capture never calls
it. Audit lifecycle/serialization and reset at source boundaries before changing it.

Not verified: actual Core Audio capture/source or sample-rate changes, Live grids/PDC/locators, real GUI,
real long-session CPU, app shutdown lifecycle. No full app build/install or commits/push. All app fixes above
remain pending; the currently installed version is unchanged.

## 2026-12-01: meter and capture fixes completed locally

Resumed the review with existing uncommitted implementation changes already in the worktree.
- Full reset now clears snapshot peaks, vector/band rings, spectrum counters, scope time and partial
  columns. Loudness reset clears true-peak filter and PSR history as well as measurement maxima.
- Stereo balance distinguishes silence from left-only/right-only input; the UI names the active channel.
- File analysis drains delayed true peaks at EOF without adding time or silence to the other meters.
  Incoming sample peaks also bound the true-peak reading from below, except during capture warm-up.
- Exact AVL energy distributions replace full-history scans and sorts for integrated loudness/LRA;
  gating and nearest-rank percentiles are preserved without truncating the session.
- Capture uses cancellable workers, waits for producer/consumer quiescence before clearing its SPSC
  ring, resets the analyzer at source boundaries, and keeps file PCM storage alive explicitly.
- Added reset/PSR/pan/EOF/distribution regression cases and scripts/test/worker.swift cancellation checks.
  Corrected the new EOF sine test to compare against zero-padding: abrupt truncation itself creates
  reconstruction overshoot, so an infinite-sine crest is not the correct reference.

Verification: release app and CLI compile with `swift build -c release --disable-sandbox
-debug-info-format none`; default debug-symbol generation is denied by this environment. Worker
cancellation, no work after stop, repeated stop, and stopping from the worker queue pass. CLI analysis
of a final-frame full-scale impulse gives 0 dBTP and 0.1 s. Synthetic distribution benchmark at
600/36,000/108,000 entries: 0.00029/0.00043/0.00047 ms per combined gating/percentile query (10,000
iterations, optimized build); this is not a measurement of real Live or GUI CPU.

Local app rebuilt at build/Kipimo.app; ad-hoc signature verifies. The usual Kilele Local Signing identity
is unavailable in this session, so /Applications/Kipimo.app is unchanged to preserve its existing
permissions. No preferences changed, no audio played, no commit/push/release or Live helper installation.
Not verified: hardware capture/source/rate changes, real Live grid/locators, GUI behaviour or long-session
CPU. All 106 core selftest checks pass (log: /private/tmp/kipimo-fixes-selftest.log).

### 2026-12-01: installation retried at the user's request
The verified local bundle still passes codesign verification. Both the default keychain search and
an explicit login.keychain-db query return zero valid signing identities. A staging-directory creation
in /Applications fails with Operation not permitted under the session's filesystem policy; the installed
app was not stopped or changed. User must copy the local build from a normal Terminal/Finder session.

### 2026-12-01: user installed the fixed build
User confirmed running the Terminal installation. Installed /Applications/Kipimo.app executable
SHA-256 matches build/Kipimo.app exactly (b06c08e30c904762d3651366a9dc49895e1377079e1ab7b58165674c4a022d58);
installed bundle passes codesign --verify --deep --strict. Runtime process inspection is unavailable
(pgrep cannot access the process list in this session). Live/GUI checks still await user feedback.

### 2026-12-01: Accessibility restored after ad-hoc installation
User reported repeated Accessibility prompts despite an enabled Settings entry after installing the
ad-hoc-signed update. Quit, remove Kipimo from Privacy & Security → Accessibility, add the
/Applications copy again, enable and reopen resolved it (user: “Works now”). Bar opening/permission
recovery confirmed by user; this does not establish the remaining meter/source-change checks.

### 2026-12-01: hold the docked bar through transient Live Accessibility failures
User reports the bar vanishes briefly when dropping plug-ins or dragging samples between lanes.
The existing failure path immediately emits a nil frame (main.swift orders the bar out). Changed
LiveDock to cache the last placement/window ID and retain it during failed AX reads for two seconds,
extending through a held left mouse button and two seconds after the last failed drag read. Explicit
hide/termination/trust loss, detected minimise, detach and stop clear the cache. Failed reads also
cancel delayed Live-window resizing. Normal window discovery/placement resumes on recovery.
This is a code-based diagnosis; the user's actual drag has not been instrumented/reproduced here.

Verified: scripts/test/dock-cache.swift passes transient failure, long drag, release grace, timeout,
recovery and clear checks; full release app builds with sandbox/debug-symbol flags recorded above;
git diff --check and ad-hoc bundle verification pass. No DSP changes, playback or preferences used.
Real Live drag/drop and minimise/quit behaviour still need the user check. Local build/Kipimo.app
updated, /Applications unchanged under the session filesystem restriction. Added scripts/install-built.sh
for the user's Terminal: signs with Kilele Local Signing before replacing the installed app, preventing
another ad-hoc permission identity change if the login keychain is accessible there. Script syntax
verified; installation/signing in the user's Terminal not yet confirmed. No commit/push/release.

### 2026-12-01: drag/drop fix confirmed
After receiving the install-built.sh instructions for the dock continuity fix, user confirmed
“Alright it worked.” User confirmation recorded; no independent installed-bundle/signature or
Live drag instrumentation performed in this follow-up.

### 2026-12-05: lighter on the CPU

Measured with `sample` (10 s) while Live was closed and the source was "All Mac sound" (the user's saved source):
Kipimo ~7 % CPU (204 CPU minutes in 4 days). Causes: analysing digital silence at full rate (~6 %: the analysis
worker ran every 4 ms, ~413 busy samples per 10 s), the 2 s Live theme check asking Launch Services for every running
app's bundle id (~1 %), and the 2 s capture refresh listing every audio process even for All Mac sound.
- `Capture.drainAudio`: after 5 s below −120 dBFS, blocks are skipped and the worker slows to 50 ms
  (`CaptureWorker.setInterval`); the first block with sound goes back to 4 ms and is analysed.
- Theme: checked when Live starts or quits (again 3 s after a quit, when Preferences.cfg is written), on light/dark
  switches (AppleInterfaceThemeChangedNotification), and every 60 s as a safety net.
- `targets()` returns at once for All Mac sound.
- Verified: build; `kipimo selftest` all pass; installed Kipimo with All Mac sound and nothing playing ~1.4 % CPU
  (analysis 14 busy samples per 10 s); silent `--file` + `--probe` test with 3 s tone / 10 s silence / 3 s tone:
  meters settle to −inf before skipping starts, integrated unchanged by the silence, back to −20.0 at once when the
  tone returns. User defaults exported before and diffed after (unchanged), re-imported. Not checked: with Live
  playing, theme change after a real Live restart. Committed with the 2026-12-01 review fixes and released as 1.0.1 (2026-12-05).
- coreaudiod still uses ~2–4 % while a global tap runs (All Mac sound); choosing Ableton Live as the source would
  release the tap whenever Live is closed.

## 2026-12-14: resonance labels no longer pile up

User: in the spectrum the frequency numbers "are all on top of each other". Cause: the resonance labels (up to 6,
including fading ones) only alternated between two lines with a fixed 62 px spacing guess; resonances can be half an
octave (~20 px on a 430 px panel) apart, so three or more stacked on each other.
- Now (`layoutResonanceLabels` in Modules.swift): text width measured; each label takes the first of up to 3 rows
  (fewer on a short panel) where it clears its neighbours by 6 px; brightest first, so fading labels give way; a label
  with no room is hidden (its band still glows); a thin line joins each label to its peak.
- Verified: release build; selftest; the placement maths with six crowded low-end peaks (3 rows used, 0 overlaps, none
  hidden). Not verified: on screen in the real app (no hidden test mode; a second instance would open a panel on
  the user's screen). Installed in /Applications and restarted 2026-12-14 (signed Kilele Local Signing; user defaults unchanged); waiting for the user to look with real music.
- Later the same day, user: "still not good"; asked for the peak labels at the bottom of the bands, with the hover
  frequency readable at the top. Now: resonance labels sit at the bottom of the panel under their bands, rows stack
  upward (12 px, up to 3), each on a dark backing (panel colour 80 %, fading with the glow); the leader lines are gone.
  The hover readout stays at the top and now has the same backing. Selftest passes; installed and restarted (user
  defaults unchanged). User confirmed it works (2026-12-14); committed and pushed.
- Released as **1.0.2** (2026-12-14, `scripts/release.sh`; tag v1.0.2 at 313c782, Kipimo.zip 495 KB, now "latest").
  kimina.co.ke links to releases/latest and names no version, so no site change was needed.

### 2026-12-16: 1.0.2 installed here and packaged for a friend's M2
- /Applications/Kipimo.app replaced with the released 1.0.2 build (it still said 1.0.1). Verified: same signing
  requirement as before, signature valid, binary matches the release, starts, Live helper copy is current. Bar and
  meters not checked on screen.
- CPU before the update, Live open: ~1 % of a core over 10 s; ~2 % average over two days.
- `~/Desktop/Kipimo 1.0.2.zip`: release app + licence + install guide. Open: result of the first install on another
  Mac (M2): Open Anyway, both permissions, bar on Live's window, Live helper.

### 2026-12-17: Correlation meter
User asked for a correlation meter. Added **Correlation** as its own meter (`CorrelationModule`, Modules.swift), next
to the Stereo meter's band bars, which stay. It shows the reading (−1…+1, "mono" / "wide" / "out of phase"), a bar
with the lowest dip of the last 3 s held, and a history graph (5/10/30 s or off) with out-of-phase stretches filled red.
Right-click → Measure: whole mix or one band (lows, mids, highs, air). It uses the existing StereoMeter values
(~300 ms average); silence (RMS below −60 dBFS, or an empty band) shows "–" and a gap. Shown by default; a meter
new to a saved order is now placed after the one before it in `Module.allCases` (Correlation lands after Stereo).
Settings: `correlationBand`, `correlationHistory`.
- Verified: release build; selftest all pass; `scripts/test/correlation-render.sh DIR` renders the meter off-screen
  with made-up readings (dark, light, a band, an 80 px bar) and the PNGs look right; installed (Kilele Local Signing,
  same requirement), running, ~1.7 % CPU idle with Live open (was ~1 %).
- Not verified: on screen in the bar with real music, its place in the user's saved order, the menus clicked.
  Not committed or released (version still says 1.0.2; the friend's zip is unchanged).
- Released as **1.0.3** (2026-12-17, `scripts/release.sh`; meter commit f8de085, tag v1.0.3 at 80950b5) and
  installed here from the release build. kimina.co.ke links to releases/latest, so no site change. The friend's
  Desktop zip is still 1.0.2.
