# Dropsight

*[Version française](README.fr.md)*

Dropsight listens to the music playing, understands it (tempo, bars, build-ups, drops, track changes, style) and turns your room into a club light show on [WLED](https://kno.wled.ge) LED controllers and DMX fixtures. It is a macOS app, and a server for Linux, a Raspberry Pi or Windows that you drive from a browser.

It is made for DJs and house parties: it follows a set played in rekordbox, Serato or anything else, sees the drop coming, and lights it.

> **Made with AI.** Dropsight's code, music analysis and translations were written with [Claude Code](https://claude.com/claude-code) (Anthropic), guided and tested by its author on real LEDs.

## What it does

- **Listens to any source**: the whole Mac, one app (Spotify, rekordbox, a browser…), or an audio file analysed ahead of time. No microphone needed (Core Audio process taps).
- **Understands the music**: tempo and beats (with the [Beat This!](https://github.com/CPJKU/beat_this) neural network), the first beat of the bar, intro / verse / chorus / build-up / drop / break, fake drops, track changes in a DJ mix, music style ([Discogs-EffNet](https://essentia.upf.edu/models.html), 400 styles).
- **DJ library**: point it at your music folder once; every track is analysed (sections, drops, sound fingerprint). When one of them plays, from any software or a USB stick on CDJs, it is recognised by its sound and its drops are known in advance.
- **Ableton Link**: follows the tempo, beats and bar of rekordbox, Serato or Ableton on the same network.
- **Lights like a light operator**: about 45 scenes, one per moment of the track, dancing in the dark (most of the room stays black, full power kept for the big moments), colour harmonies (mono, close or contrasting duos and trios), a strobe for the end of build-ups and the drops, a rare mega drop.
- **Your room, your way**: place each LED strip anywhere in the room (top view and 3D), several WLEDs, several strips per data cable, RGBW, Art-Net and sACN for DMX fixtures (colour, dimmer, strobe, pan/tilt, fog).
- **Hands on when you want**: force a moment, a scene, colours or a harmony; flash, strobe, blackout, drop and mega drop buttons; 8 memories; MIDI pads and knobs (learn mode), MIDI clock, OSC, global hotkeys, the macOS menu bar.
- **Control page**: the window is a web page the app serves, its tabs in the title bar; with "open to the local network" a phone or tablet on the Wi-Fi can drive the show (with a key carried by the link).
- **Safe for eyes**: at most 3 flashes per second (WCAG 2.3.1, ITU-R BT.1702) except in the "Festival" profile (6, with a warning); no saturated red flashes; forced rest after too much strobe.
- **5 languages**: English, French, Spanish, German, Italian.

## Where it runs

| | Mac app | Server (Linux, Raspberry Pi, Windows with WSL) |
|---|---|---|
| Show, scenes, room, WLED / Art-Net / sACN, control page | ✓ | ✓ (page in a browser) |
| Sound | the whole Mac or one app, an audio file | what the machine plays, or a sound card's input |
| Beat This! tempo and style network | ✓ | not yet (Core ML; an ONNX version comes next) |
| DJ library, Ableton Link, OSC | ✓ | ✓ |
| MIDI, global hotkeys, the track playing in Spotify or Music, WLED discovery, latency calibration | ✓ | — (add WLEDs by IP address) |

## Mac app

### Requirements

- macOS 14.2 or later
- Xcode 26 or later to build (the icon is an Icon Composer file)
- WLED controllers on the same network, and/or an Art-Net / sACN node for DMX

### Build and run

```bash
./build-app.sh && open build/Dropsight.app
```

- The first time, macOS asks for **audio recording** (sound only, not the screen), **local network** (to find and drive your WLEDs), and optionally the **microphone** (only for the automatic latency calibration).
- The script signs the app with a stable local certificate kept in `.signing/` (ignored by git), so macOS keeps its permissions from one build to the next.
- To distribute it: `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=… ./build-app.sh` signs with a Developer ID and notarises.

Tests: `swift test` (and `docker build .` to check the Linux server still builds). Analysis on annotated tracks (Harmonix Set, GTZAN…): `swift run -c release ShowEval <folder>`, with a `<name>.beats` file next to each audio file.

## Server (Linux, Raspberry Pi, Windows)

The same show without the Mac window: the server listens to the machine's sound and you drive it from a browser (phone, tablet, laptop) on port 8765. It needs about 10 % of one core and 30 MB of memory, so a Raspberry Pi 4 or 5 next to the LEDs is enough.

```bash
swift build -c release --product Dropsight --static-swift-stdlib
sudo install .build/release/Dropsight /usr/local/bin/dropsight
sudo mkdir -p /usr/local/share/dropsight && sudo cp -R Web /usr/local/share/dropsight/
dropsight --library ~/Music
```

Or with Docker, the sound coming from a sound card's input:

```bash
docker build -t dropsight .
docker run --network host --device /dev/snd -v dropsight:/root/.config -e DROPSIGHT_CAPTURE="arecord -q -t raw -f FLOAT_LE -r 48000 -c 1" dropsight
```

- **Sound**: by default what the machine plays (`parec`, PulseAudio or PipeWire), otherwise its default input (`arecord`). `DROPSIGHT_CAPTURE` sets any command that writes raw 48 kHz mono float32, e.g. a USB sound card plugged into the mixer's booth output: `DROPSIGHT_CAPTURE="arecord -q -D hw:1 -t raw -f FLOAT_LE -r 48000 -c 1" dropsight`.
- At launch it prints the page's addresses, with the key other devices need. Settings are kept in `~/.config/dropsight.plist`; `ffmpeg` reads the library's files.

### On Windows (WSL)

The Linux server also runs on Windows 11 in WSL, driven from the browser at http://localhost:8765:

1. In PowerShell: `wsl --install -d Ubuntu`. For phones and Art-Net broadcasts to reach it, put `[wsl2]` and `networkingMode=mirrored` in `%UserProfile%\.wslconfig`, then `wsl --shutdown`.
2. In Ubuntu: install Swift (swift.org/install/linux), `sudo apt install pulseaudio-utils ffmpeg`, then build and install as above.
3. **Sound**: in WSL, Dropsight listens to Windows' default *recording* device. To light what Windows plays, set "Stereo Mix" (Sound settings → Recording, show disabled devices) or a virtual cable such as VB-Cable as the default recording device; or plug the mixer into the line input.
4. `dropsight --library /mnt/c/Users/<you>/Music`

## Privacy

Everything runs on your machine. Nothing is sent anywhere, except, if you turn it on, the title and artist of the track playing to Deezer to find its genre. The control page only answers this machine unless you open it to your local network.

## Project layout

| Folder | What's inside |
|---|---|
| `Sources/ShowCore` | Analysis, light engine, outputs (DDP, Art-Net, sACN), web server. No UI; this is what the tests cover. |
| `Sources/Dropsight` | The macOS app and the Linux server: audio capture, pipeline, controls (MIDI, OSC, hotkeys), menus, the page's API. |
| `Sources/ShowEval` | Command-line tool to score the analysis on real tracks. |
| `Web` | The control page (plain HTML, CSS and JS) and its translations. |
| `Models` | Core ML models (Beat This!, Discogs-EffNet) and their licences. |
| `Vendor/AbletonLink` | Ableton Link SDK and Asio. |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

Dropsight is free software under the **GNU General Public License v3.0 or later** ([LICENSE](LICENSE)). It has to be: it includes Ableton Link, which is GPL v2 or later.

Third-party parts keep their own licences:

| Part | Author | Licence |
|---|---|---|
| [Beat This!](https://github.com/CPJKU/beat_this) model (`Models/BeatThis.mlmodelc`) | CPJKU, JKU Linz | MIT |
| [Discogs-EffNet](https://essentia.upf.edu/models.html) model (`Models/EffNetDiscogs.mlmodelc`) | MTG, Universitat Pompeu Fabra | CC BY-NC-SA 4.0, **non-commercial use only** |
| [Ableton Link](https://github.com/Ableton/link) (`Vendor/AbletonLink`) | Ableton AG | GPL v2 or later |
| [Asio](https://think-async.com/Asio/) (`Vendor/AbletonLink/asio`) | Christopher M. Kohlhoff | Boost Software License 1.0 |

Because of the Discogs-EffNet model, a build that ships it can't be sold or used commercially. The app works without it: delete `Models/EffNetDiscogs.mlmodelc` and the style is guessed from tempo and drums instead.

WLED is a trademark of its authors; Dropsight is not affiliated with WLED, Ableton, rekordbox or Serato.
