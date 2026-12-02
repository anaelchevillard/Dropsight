![alt text](https://raw.githubusercontent.com/anaelchevillard/Dropsight/5fba18cd5f2e3c1df769985934bda84ad4d44b4b/Resources/banner.png?token=BCJOVEU6SKH4YUJKGUOMRSDLCCXRM)


<div align="center">

<img src="Resources/banner.png" alt="Dropsight: the best WLED app to light up your party" width="100%">

**Turns any music into a club light show on your WLED LEDs and DMX lights, live, drops included.**

[![License: GPL v3](https://img.shields.io/badge/license-GPL%20v3-blue.svg)](LICENSE)
![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple)
![Linux · Raspberry Pi · Windows (WSL)](https://img.shields.io/badge/server-Linux%20%C2%B7%20Raspberry%20Pi%20%C2%B7%20Windows-orange?logo=linux&logoColor=white)

*[Version française](README.fr.md)*

</div>

Dropsight listens to whatever is playing (Spotify, rekordbox, Serato, a DJ set on CDJs), understands the music, and lights your room like a light operator would: calm in the verses, rising with the build-up, all-in on the drop. No timecode, no pre-scripting, no microphone needed.

## Features

- 🎧 **Any source, live**: the whole Mac, one app, or a sound card input. Nothing to prepare.
- 🧠 **Understands the music**: tempo, bars, intro / chorus / build-up / drop / break, fake drops, track changes in a mix, music style.
- 💡 **Lights like a pro**: about 45 scenes, colour harmonies, strobe on the drops, darkness kept for contrast.
- 🏠 **Your room**: place each LED strip in a 3D view; WLED (DDP), Art-Net and sACN for DMX fixtures (pars, moving heads, fog).
- 🎛️ **Hands on when you want**: flash, strobe, blackout, drop buttons, MIDI controllers, OSC, Ableton Link.
- 📱 **Drive it from your phone**: the control page opens in any browser on your Wi-Fi.
- 👀 **Safe for eyes**: flashes kept under the epilepsy limit (3 per second), no saturated red flashes.

## How it compares

| | **Dropsight** | [LedFx](https://www.ledfx.app) | [WLED Audio Reactive](https://kno.wled.ge/advanced/audio-reactive/) | [SoundSwitch](https://www.soundswitch.com) | [rekordbox Lighting](https://rekordbox.com/en/feature/lighting/) |
|---|:-:|:-:|:-:|:-:|:-:|
| Free and open source | ✅ | ✅ | ✅ | ❌ | ❌ |
| Works with any music player or DJ software | ✅ | ✅ | ✅ | ❌ | ❌ |
| Follows the tempo and the beat | ✅ | 🟡 | 🟡 | ✅ | ✅ |
| Detects build-ups and drops live | ✅ | ❌ | ❌ | ❌ | ❌ |
| Knows the song structure (intro, chorus, break) | ✅ | ❌ | ❌ | ✅ | ✅ |
| No track preparation needed | ✅ | ✅ | ✅ | ❌ | ❌ |
| WLED LED strips | ✅ | ✅ | ✅ | ❌ | ❌ |
| DMX fixtures (Art-Net, sACN) | ✅ | 🟡 | ❌ | ✅ | ✅ |
| Ableton Link | ✅ | ❌ | ❌ | ✅ | ✅ |
| Control from a phone browser | ✅ | ✅ | ✅ | ❌ | ❌ |
| Built-in limit on flashes for epilepsy safety | ✅ | ❌ | ❌ | ❌ | ❌ |

✅ yes · 🟡 partly · ❌ no. From each product's public documentation, December 2026.

## Install

### Mac app

**[⬇ Download the latest release](https://github.com/anaelchevillard/Dropsight/releases/latest)** (macOS 14.2+, Apple Silicon). Unzip, move Dropsight to Applications. The first time, macOS can't verify it: open **System Settings → Privacy & Security** and click **Open Anyway**.

Or build it yourself, with [Xcode 26](https://apps.apple.com/app/xcode/id497799835):

```bash
git clone https://github.com/anaelchevillard/Dropsight.git
cd Dropsight
./build-app.sh && open build/Dropsight.app
```

The first time, allow **audio recording** (sound only, not the screen) and **local network** (to reach your lights).

### Server: Linux, Raspberry Pi, Windows

Same show, driven from a browser. A Raspberry Pi 4 next to the LEDs is enough.

```bash
docker build -t dropsight https://github.com/anaelchevillard/Dropsight.git
docker run --network host --device /dev/snd -v dropsight:/root/.config \
  -e DROPSIGHT_CAPTURE="arecord -q -t raw -f FLOAT_LE -r 48000 -c 1" dropsight
```

Building without Docker, sound settings, Windows through WSL: see the **[server guide](docs/server.md)**.

## Getting started

1. Open the **Devices** tab: your WLEDs are found on the network (or add them by IP address).
2. In the **Room** tab, place your strips.
3. Play music and press **Start**.

## Contributing

Bug reports, light scenes and translations are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[GPL v3 or later](LICENSE). It includes [Ableton Link](https://github.com/Ableton/link) (GPL v2+), the [Beat This!](https://github.com/CPJKU/beat_this) model (MIT) and the [Discogs-EffNet](https://essentia.upf.edu/models.html) model (CC BY-NC-SA 4.0: **no commercial use** of a build that ships it; delete `Models/EffNetDiscogs.mlmodelc` to lift that).

Everything runs on your machine; nothing is sent anywhere, except the track's title to Deezer to find its genre, if you turn that on.

WLED is a trademark of its authors. Dropsight is not affiliated with WLED, Ableton, AlphaTheta (rekordbox), Serato or inMusic (SoundSwitch).

> Made with [Claude Code](https://claude.com/claude-code), guided and tested on real LEDs by its author.
