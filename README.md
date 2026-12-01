# TimelapseRecorder

A macOS menu bar app for screen timelapses. Click once to start: it grabs **one frame every 5 seconds** from every display. Click again to stop, and you get a **30 fps MP4 on your Desktop** for each display. One hour of work becomes 24 seconds of video.

Native Swift (ScreenCaptureKit + AVFoundation), no dependencies, no Dock icon.

## Features

- Start and stop by clicking the menu bar icon or pressing the global hotkey **⌃⌥⌘T**
- Records every connected display at native resolution (e.g. 3024×1964) and saves one video per display
- Pauses automatically while the screen is locked, asleep or showing the screensaver, so you don't get black frames
- Crash-safe: frames are written to disk as they're taken, and an unfinished recording is turned into a video on next launch
- Quitting during a recording saves the video first
- Shows a notification when the video is saved; click it to reveal the file in Finder

## Requirements

macOS 14 Sonoma or later, on Apple Silicon or Intel. Tested on macOS 15.7 (Apple Silicon).

## Privacy

Everything stays on your Mac. TimelapseRecorder has no network code: no uploads, no analytics, no update checks. You can check this in [`Sources/`](Sources/).

**What gets captured**
- A screenshot of every connected display every 5 seconds, including the mouse pointer. Extended displays such as Sidecar (iPad) or AirPlay screens are recorded too.
- Everything visible on screen is captured: messages, notifications, documents and every open window. If anything sensitive was on screen, stop recording or check the video before you share it.
- No audio. The macOS setting is called "Screen & System Audio Recording", but the app only takes screenshots. It doesn't use the microphone or the camera.
- Nothing is captured while the screen is locked, asleep or showing the screensaver.

**Where it's stored**
- While you record, frames are saved as ordinary, unencrypted JPEG files in `~/Library/Application Support/TimelapseRecorder/Sessions/`. Anyone who can open your user account can read them, and FileVault encrypts them at rest if you have it turned on.
- Frames are deleted as soon as the video is made. If encoding fails, they're kept so the next launch can retry. Quit the app and delete that folder to remove them yourself.
- Finished videos go to your Desktop, or to `~/Movies` if Desktop access is denied. What happens to them after that is up to you.
- Settings are stored with `defaults` under `com.local.TimelapseRecorder`: the capture interval, the frame rate, and whether you've already been asked for screen permission.

**Permissions it asks for**

| Permission | Why |
|---|---|
| Screen & System Audio Recording | To take the screenshots |
| Desktop folder | To save videos to the Desktop |
| Notifications (optional) | To tell you when a video is saved. If you turn them off, the app sends a basic notification through `/usr/bin/osascript` instead |

It doesn't need Accessibility, Input Monitoring, Full Disk Access, the microphone or the camera. The ⌃⌥⌘T hotkey uses the system's hotkey registration, so it doesn't see any other keys you press.

[Uninstall](#uninstall) explains how to remove the app with all of its files and permissions.

## Install

### Option A: Download the app

1. Download `TimelapseRecorder-<version>-macOS-universal.zip` from the [Releases page](https://github.com/magicianingoldencity/timelapse-recorder/releases/latest) and double-click it to unzip.
2. Drag `TimelapseRecorder.app` into your **Applications** folder.
3. Open it. macOS blocks the first launch because the app isn't notarized (that requires a paid Apple Developer account). To allow it:
   - **macOS 15 Sequoia and later:** click **Done** on the warning, open **System Settings → Privacy & Security**, scroll down to **Security**, click **Open Anyway** next to the TimelapseRecorder message, and confirm with your password.
   - **macOS 14 Sonoma:** Control-click the app in Applications, choose **Open**, then click **Open** again.
   - **Or, in Terminal:** `xattr -dr com.apple.quarantine /Applications/TimelapseRecorder.app`

   You only need to do this once.

The release is built by `release.sh` from the source in this repository. If you'd rather not run a downloaded binary, use option B.

### Option B: Build from source

Building needs the Xcode Command Line Tools (the full Xcode isn't required):

```bash
xcode-select --install
```

Then:

```bash
git clone https://github.com/magicianingoldencity/timelapse-recorder.git
cd timelapse-recorder
./install.sh
```

This compiles the app, installs it to `~/Applications/TimelapseRecorder.app` and launches it. To build without installing, run `./install.sh --build` (output goes to `build/`).

## First run: permissions

1. **Notifications:** asked at launch. Allow them so you're told when a video is saved.
2. **Screen & System Audio Recording:** asked the first time you click the icon. Turn on TimelapseRecorder in **System Settings → Privacy & Security → Screen & System Audio Recording**, then choose **Quit & Reopen**.
3. **Desktop folder:** asked when you start recording. If you deny it, videos are saved to `~/Movies` instead.

From macOS 15 on, the system may ask about once a month whether TimelapseRecorder can keep recording your screen. That prompt comes from macOS, not from the app.

## Usage

| Action | What it does |
|---|---|
| Click the icon, or press ⌃⌥⌘T | Start recording. Do it again to stop and save |
| Right-click (or Control-click) the icon | Menu: status, Show Latest Video in Finder, Launch at Login, Quit |
| Hover over the icon | Elapsed time, frames captured, and resulting video length |

Icon states: ⏺ idle · 🔴 recording · 🟠 paused (screen locked or asleep) · ⏳ creating video

Output files:

- One display: `~/Desktop/Timelapse 2026-11-30 18.20.11.mp4`
- Several displays: `~/Desktop/Timelapse 2026-11-30 18.20.11 - Built-in Retina Display.mp4`, `… - DELL U2720Q.mp4`

## Settings

You can change the capture interval and the frame rate. Changes apply from the next recording, with no restart needed:

```bash
defaults write com.local.TimelapseRecorder interval -float 10   # one frame every 10 s (default 5)
defaults write com.local.TimelapseRecorder fps -int 24          # 24 fps output (default 30)
defaults delete com.local.TimelapseRecorder interval            # back to the default
```

## How it works

- While recording, each frame is saved as a JPEG in `~/Library/Application Support/TimelapseRecorder/Sessions/<start time>/<display number>/`.
- When you stop, AVFoundation encodes the frames into an H.264 MP4 (BT.709, about 0.12 bits per pixel, which keeps on-screen text sharp), moves it to the Desktop, and deletes the frames.
- Disk use: about 1 GB of temporary frames per Retina display per hour of recording, deleted once the video is made. One hour of recording produces a video of about 80 MB.
- A display connected mid-recording is recorded from that point on. A display disconnected mid-recording gets a video that ends when it was unplugged.

## Troubleshooting

**I can't see the menu bar icon.**
On MacBooks with a notch, macOS hides menu bar icons that don't fit when the bar is crowded. Hold ⌘ and drag other icons out of the menu bar to make room. ⌃⌥⌘T works even while the icon is hidden.

**After rebuilding from source, it asks for Screen Recording permission again.**
Builds are ad-hoc signed, so every build has a new signature and macOS drops the old permission. `install.sh` clears the stale entry, so just grant permission again on the first click.

**The build fails with `redefinition of module 'SwiftBridging'` or "this SDK is not supported by the compiler".**
Some Command Line Tools installs leave a stale `module.modulemap` in `/Library/Developer/CommandLineTools/usr/include/swift/`. `install.sh` detects it and works around it. To fix it for good:

```bash
sudo rm /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
```

## Uninstall

```bash
osascript -e 'tell application id "com.local.TimelapseRecorder" to quit'
rm -rf /Applications/TimelapseRecorder.app ~/Applications/TimelapseRecorder.app
rm -rf ~/Library/Application\ Support/TimelapseRecorder
defaults delete com.local.TimelapseRecorder
tccutil reset ScreenCapture com.local.TimelapseRecorder
```

## Development

```
Sources/
  main.swift          entry point, plus two command-line test modes
  AppDelegate.swift   menu bar UI, start/stop, notifications, permissions, lock detection
  Recorder.swift      timed ScreenCaptureKit screenshots of all displays
  Encoder.swift       JPEG frames → H.264 MP4 (AVAssetWriter)
  SessionStore.swift  temp file layout, naming, crash recovery, save location
  HotKey.swift        global hotkey (Carbon; no Accessibility permission needed)
install.sh            build (ARCHS="arm64 x86_64" for universal), install, launch
release.sh            universal build + zip for a GitHub release
```

Test modes that don't need Screen Recording permission:

```bash
BIN=build/TimelapseRecorder.app/Contents/MacOS/TimelapseRecorder
$BIN --encode <frames folder> out.mp4 [fps]                  # one folder of JPEGs → one video
$BIN --encode-session <session folder> <output folder> [fps]  # full multi-display encode, naming and cleanup
```

To publish a release, bump `CFBundleShortVersionString` in `Info.plist`, run `./release.sh`, and upload the zip it prints.

## License

[MIT](LICENSE)
