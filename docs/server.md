# Dropsight server (Linux, Raspberry Pi, Windows)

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

## On Windows (WSL)

The Linux server also runs on Windows 11 in WSL, driven from the browser at http://localhost:8765:

1. In PowerShell: `wsl --install -d Ubuntu`. For phones and Art-Net broadcasts to reach it, put `[wsl2]` and `networkingMode=mirrored` in `%UserProfile%\.wslconfig`, then `wsl --shutdown`.
2. In Ubuntu: install Swift (swift.org/install/linux), `sudo apt install pulseaudio-utils ffmpeg`, then build and install as above.
3. **Sound**: in WSL, Dropsight listens to Windows' default *recording* device. To light what Windows plays, set "Stereo Mix" (Sound settings → Recording, show disabled devices) or a virtual cable such as VB-Cable as the default recording device; or plug the mixer into the line input.
4. `dropsight --library /mnt/c/Users/<you>/Music`

## What the server doesn't do yet

The neural beat tracking and style recognition (Core ML; an ONNX version comes next), finding WLEDs by themselves (add them by IP address), MIDI, global hotkeys, the track playing in Spotify or Music, playing an audio file, latency calibration.
