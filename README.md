# Kipimo

A free meter bar for Ableton Live on macOS. Kipimo (Swahili for "measure") sits on top of Live's window and listens to
what Live plays. Nothing goes on your master track and there's no routing to set up. It takes its colours from Live's
theme.

- **Loudness**: momentary, short-term and integrated LUFS and true peak as four bars on one scale, with your target
  and ceiling marked; loudness range (LRA), PSR, sample peak and the gap to your target. Measured to ITU-R BS.1770-4 /
  EBU R 128, true peak at 8× oversampling.
- **VU**: a needle per channel (or one for mid), with the 0 VU reference and a peak light you choose.
- **Spectrum**: filled curve from 10 Hz to 22 kHz, L+R, L/R or M/S, tilt, speed and range; resonances glow and are
  named with their frequency and note.
- **Spectrogram**: the spectrum over time.
- **Stereo**: a polar or Lissajous figure coloured by band (lows, mids, highs, air) with glowing trails, plus
  correlation per band.
- **Correlation**: phase correlation on its own, from −1 (out of phase) through 0 (wide) to +1 (mono), with the
  lowest dip of the last 3 s held and a history of the last 5, 10 or 30 s, so a moment that went out of phase still
  shows after it passed. Right-click to measure the whole mix or one band (lows, mids, highs, air).
- **Waveform**: DJ-style colours (3-band like rekordbox, or classic RGB), with Live's bars, beats, bar numbers and
  locators when the Kipimo helper runs in Live. It holds still when Live stops, so you can look at a section.

Drag meters to reorder them, drag the edges between them to change their width, drag the bar's bottom edge to change
its height, or open any meter in its own window. Right-click a meter for its options.

## Download and install

Needs macOS 14.2 or newer on Apple Silicon.

1. Download `Kipimo.zip` from the [latest release](https://github.com/Kimina-Santuri/kipimo/releases/latest),
   unzip it and move `Kipimo.app` to Applications.
2. Open it. It isn't signed by Apple, so macOS stops it the first time: open System Settings → Privacy & Security
   and choose **Open Anyway**.
3. Allow the two permissions it asks for:
   - **Audio recording** (System Settings → Privacy & Security → Screen & System Audio Recording, audio only), so it
     can hear Live.
   - **Accessibility**, so it can sit on Live's window. Without it, choose Position → Floating bar in Kipimo's menu.

Kipimo lives in the menu bar (a gauge icon). From there you choose what it listens to (Live, any app or all Mac
sound), its position, which meters show and the colours.

## The Live helper (bars, beats and locators)

For a waveform grid that follows Live's bars, beats and locators, Kipimo needs a small helper script running inside
Live. It tells Kipimo only the song position, tempo, time signature, locators and how much delay the set's plugins
add, over this Mac's local network (127.0.0.1). It changes nothing in Live and uses no MIDI.

1. In Kipimo's menu choose **Live helper → Install the helper into Live**. It copies the `Kipimo` folder from
   [`LiveHelper/`](LiveHelper/Kipimo) to `~/Music/Ableton/User Library/Remote Scripts/`.
2. Restart Live.
3. In Live, open Settings → Link, Tempo & MIDI and choose **Kipimo** in an empty Control Surface slot (Input and
   Output: None).

The grid lines up with what you hear by itself: Kipimo adds Live's plugin delay to a small delay it learns from your
kicks. The scope's corner shows the tempo and how far the kicks sit from the lines. Right-click the scope → Grid for
manual alignment and other options.

## Build from source

Needs the Xcode command-line tools (no Xcode).

```sh
swift build -c release && .build/release/kipimo selftest   # checks the meters against the EBU test cases
scripts/build.sh --install                                  # builds Kipimo.app, copies it to /Applications, opens it
```

`kipimo analyze FILE` prints the loudness of an audio file. See [AGENTS.md](AGENTS.md) for how it works and the
project's history.

## Privacy

Kipimo only measures. It records nothing, saves no audio and sends nothing off your Mac.

## Licence

MIT (see [LICENSE](LICENSE)). Not affiliated with or endorsed by Ableton.
