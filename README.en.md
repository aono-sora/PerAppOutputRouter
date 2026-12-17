# PerAppOutputRouter

[日本語](README.md)

A tiny macOS menu bar app that sends **one app's audio** to **an output device of your choice** — and keeps doing so between tracks.

Example: send Safari (Amazon Music, YouTube, …) to a virtual device such as [BlackHole 2ch](https://existential.audio/blackhole/), while system sounds and every other app keep using the Mac's built-in speakers.

> **Status: experimental (v0.x).** Provided AS IS, without warranty. Tested only on two Mac minis. See [Known limitations](#known-limitations).

## Author

Made by あおのそら (@aono_sora), with Claude Code (Anthropic's AI coding tool).

## Author's note

I wanted system sounds to go to the default audio device, and only Amazon Music playing in the browser to go to my audio DAC.  
Apps that do this already exist, but for my purposes they were either too expensive or didn't work the way I wanted.  
So I decided to build one myself, asked Claude Code, and ended up with something that mostly achieves the goal.  
For now it cannot separate individual browser tabs; routing is per app.  
I have only tried it on two Mac minis, so there may be hidden bugs. Thank you for your understanding.  

## Why

Per-app output switchers that react to "this app started playing sound" can leave a gap: when a streaming service moves from one track to the next, the app stops and restarts its audio stream, and the first moments of the next track leak out of the default device before the switcher catches up.

PerAppOutputRouter attaches to the target app's audio processes (a *Core Audio process tap*) and keeps that attachment alive, so the routing does not depend on the app being audible at any given moment.

## Features

- Pick any running **app** and any **output device** from the menu (nothing is hard-coded).
- Handles apps whose audio comes from helper processes (e.g. Safari's WebKit GPU process).
- The original output is muted while routing, so you don't hear the app twice.
- Switching app or device is make-before-break: no burst from the old output.
- Short fade-in on every (re)start to avoid pops.
- Optional **Volume control** (off by default): follows the system volume, or uses the volume keys when the default output has no volume control.
- Optional **Launch at login** (off by default).
- Menu bar icon shows the state: routing / waiting / off.

## Requirements

- macOS 14.4 or later (Process Tap API). Apple Silicon and Intel.
- A destination device. For virtual devices, install e.g. BlackHole yourself.

## Install

### From a release zip (if provided)

1. Unzip and move `PerAppOutputRouter.app` to `/Applications`.
2. The app is **ad-hoc signed, not notarized**. Remove the quarantine flag once:
   ```bash
   xattr -dr com.apple.quarantine /Applications/PerAppOutputRouter.app
   ```
3. Open it (right-click → Open the first time).

### From source

Requires Xcode Command Line Tools (Swift 5+).

```bash
git clone https://github.com/aono-sora/PerAppOutputRouter.git
cd PerAppOutputRouter
./build.sh
open PerAppOutputRouter.app
```

`build.sh` produces a universal (arm64 + x86_64) `PerAppOutputRouter.app` in the repository root.

## Usage

1. Click the menu bar icon.
2. Choose **Target app** (default: Safari) and **Output device** (default: BlackHole 2ch if present).
3. Turn on **Routing**.
4. The first time, macOS asks for permission to capture audio — allow it.
5. Optional: enable **Launch at login**.

The first line of the menu shows the current state, including errors.

## Volume control

Turn on **音量コントロール** (Volume control) in the menu. The mode is chosen automatically:

- **The default output device has a volume control** (e.g. built-in speakers): the routed audio follows the macOS volume and mute. If the destination is that same device, the device's own volume applies.
- **The default output device has no volume control** (many USB DACs and audio interfaces): use the volume and mute keys (`⇧⌥` for fine steps) or the slider in the menu. The keys require permission in System Settings → Privacy & Security → Accessibility; the slider does not. If the keys stop working after replacing the app, remove it from that list and add it again.

If the default switches to a device with a higher volume, the current level is kept until you lower the system volume to meet it. Turning the feature off returns to 100% over about 2 seconds.

## How it works

For the selected app, the app finds its audio processes (the app itself plus related helper processes), creates a Core Audio **process tap** with *muted-when-tapped* behaviour, wraps the tap and the chosen output device in a private **aggregate device** (with drift compensation), and copies the tapped audio to the output in an IO callback. A timer and Core Audio notifications rebuild the route when the process list changes.

## Known limitations

- Routing is **per app, not per tab**. If you also use the same browser for other audio, it follows the same route.
- If the target's audio process only appears when it first plays sound, the very first moments after launching the app may still come out of the default device.
- Not notarized (see Install).
- Verified so far: Safari → BlackHole 2ch. Other apps/browsers are untested — reports welcome.
- Intel builds are produced but untested.
- Long-session behaviour (hours), sleep/wake and device hot-plug have had limited testing.

## Privacy

PerAppOutputRouter processes audio locally and does not use the network. When Volume control is on and Accessibility is granted, it watches system media-key events, acts only on volume up/down/mute, and passes everything else through without recording it. A small diagnostic log is written to `~/Library/Logs/PerAppOutputRouter.log` (levels and timing only, no audio).

## Contributing

Issues and pull requests are welcome. Useful reports include: macOS version, target app, output device, and the log file above.

## License

[MIT](LICENSE)
