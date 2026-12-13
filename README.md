<img src="docs/icon.png" width="160" align="right" alt="Rave It Out Studio icon">

<img src="docs/logo.png" width="420" alt="Rave It Out Studio">

# Rave It Out Studio

A native iPad audio editor for Rave It Out developers. It's Audacity-style, built for the Apple Pencil,
and themed in the Rave It Out Season 2 colours.

![Editor](docs/editor.png)

> **What this is:** a new SwiftUI + UIKit app inspired by Audacity's workflow. It contains no Audacity code.
> Audacity's desktop interface (wxWidgets) can't run on iPadOS, so the editor, engine and effects here
> are written from scratch for iPad.

## Highlights

- **Apple Pencil scrubbing.** Drag the Pencil across the waveform and the audio follows like a record
  under your hand: forwards, backwards, at any speed. Press harder for louder scrub. On iPads with
  Pencil hover, a time cursor follows the tip.
- **Pencil modes:** Scrub (default), Select, or Draw (zoom in until you see samples, then redraw the waveform).
- **Pencil double-tap / squeeze** follows your system Pencil setting: play/pause, switch to the previous
  Pencil mode, or (Pencil Pro squeeze) a tool palette right where the Pencil is hovering.
- **Fingers move the view, the Pencil works the audio.** One finger scrolls in any direction with native
  momentum and bounce, through time and down through all tracks. Pinch **sideways** to zoom the waveform in time;
  pinch **up and down** to make tracks taller or shorter.
- **Selecting with fingers works like text:** touch and hold, then drag to select (across tracks too). Drag the
  pink handles to adjust it. Lift your finger and the edit menu appears (Cut, Copy, Paste, Delete, Play,
  Trim, Silence, Split New, Duplicate, Label, Zoom to Selection). Tap inside a selection to bring the menu back.
- **Taps:** tap to place the cursor, double-tap to select a whole clip, **two-finger tap to undo, three-finger tap to redo**.
- **Trackpad and mouse:** scroll and pinch on the trackpad; click and drag to select.
- **Haptics** when you grab handles, snap to beats, undo, and finish a zoom.
- **Ruler:** tap to play from that point (Quick-Play); drag to scrub with a finger. Time Shift mode drags whole tracks.
- **Multitrack:** mute, solo, gain, pan, colours, resize, reorder, duplicate, split stereo, mix down to mono,
  label tracks.
- **Undo and redo** for everything, plus ⌘Z / ⇧⌘Z on a keyboard.
- **Recording** from the mic or an audio interface into a new track, overdubbing what's already there.
- **Play-at-speed** (0.25×–2×), looped selection playback, live level meters.

## Formats

| | Import | Export |
|---|---|---|
| WAV (16/24/32-bit float) | ✓ | ✓ |
| AIFF (16/24-bit) | ✓ | ✓ |
| CAF | ✓ | ✓ |
| FLAC (16/24-bit) | ✓ | ✓ |
| Apple Lossless (M4A) | ✓ | ✓ |
| AAC / M4A | ✓ | ✓ |
| **Ogg Vorbis** | ✓ (libvorbis) | ✓ (libvorbis, quality 0–10) |
| **MP3** | ✓ | ✓ (LAME, CBR 128–320 or VBR) |
| MP2, AC3, AMR, AU, 3GP, audio from video files | ✓ | — |

16-bit exports use TPDF dither, as Audacity does by default. Exports can be resampled
(22.05–96 kHz), mixed to mono, limited to the selection or to selected tracks, and tagged with
title and artist. Labels export as an Audacity-compatible `.txt`.

## Effects, generators, analysis

**Volume & compression:** Amplify, Normalize, Loudness Normalization (LUFS, ITU-R BS.1770), Compressor, Limiter.
**Fading:** Fade In and Fade Out (linear, log, exponential, S-curve).
**EQ & filters:** Bass and Treble, 10-band Graphic EQ, Low-Pass, High-Pass, Notch.
**Noise & repair:** Noise Reduction (noise-profile based, like Audacity's), Noise Gate, Clip Fix, Remove DC Offset.
**Pitch & tempo:** Change Tempo, Change Pitch, Change Speed and Pitch, **Change BPM** (from → to, for charts).
**Delay & reverb:** Echo, Reverb, Tape Delay.
**Distortion & modulation:** Distortion, Tremolo, Bitcrusher.
**Special:** Reverse, Invert, Repeat, Truncate Silence, Stereo Width.
**Generate:** Tone, Chirp, Noise (white, pink, brown), Silence, **Rhythm Track** (metronome click to check sync).
**Analyze:** Plot Spectrum (with note names), **Find Tempo** (BPM and first beat), Find Clipping, Measure Loudness.

Every effect has Preview, and it remembers your last settings.

## Syncing: iCloud Drive, Dropbox, Google Drive

Projects are `.riostudio` packages: `project.json` plus raw 32-bit float audio. Keep them anywhere the
**Files** app reaches, such as iCloud Drive, Dropbox, Google Drive, OneDrive or On My iPad. They sync through those
apps. No account or sign-in to any audio service is needed. Imports and exports go through the same
system pickers, so every Files provider works.

## Keyboard (Magic Keyboard / any keyboard)

Space play/stop · R record · J/K start/end · ⌘X/C/V cut/copy/paste · ⌫ delete · ⌘A select all ·
⌘T trim · ⌘L silence · ⌘D duplicate · ⌘B add label · ⌘1/⌘3 zoom in/out · ⌘E zoom to selection · ⌘F fit

## Building

Requires Xcode 16+ and iPadOS or iOS 18+ (iPad first; iPhone also supported).

```bash
brew install xcodegen
xcodegen generate
open RaveItOutStudio.xcodeproj
```

Set your own signing team in the target's Signing settings, then run on an iPad.

## Not done yet (compared with Audacity on the Mac)

- Multiple clips per track with gaps (each track is currently one continuous clip; Time Shift moves the whole track)
- Spectrogram track view, envelope tool, multi-tool
- Third-party plugins (AUv3 hosting planned; VST/LV2/Nyquist aren't possible on iPadOS)
- Macros, batch processing, Opus/WavPack/MIDI import, real-time effects stack
- Built-in sync engines (Files providers cover iCloud, Dropbox and Google Drive today)

## Licence

Our code: the [Unlicense](LICENSE) (public domain). Bundled libraries keep their own licences, and the
Rave It Out branding is excluded. See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
