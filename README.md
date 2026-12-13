<img src="docs/icons/reel-wordmark-light.png" alt="Reel" width="120">

A tiny macOS menu bar app for the screen clips you share every day. Record an area or a window, trim it, speed it up, and paste a GIF or MP4 in a few seconds. You can also convert any video from Finder.

<p>
  <img src="website/img/app-menu.svg" alt="Menu bar popover" width="360">
  <img src="website/img/app-editor.svg" alt="Editor with trimmer" width="440">
</p>

## Features

- **Menu bar app:** Screenshot ⌥⇧4, Area ⌥⇧5, Window ⌥⇧6, stop ⌘⇧2. No Dock icon.
- **Recording:** an area or a window, with an optional mic (live level meter), click rings and pause. Reel's own UI never shows up in the video.
- **Screenshots:** an area or a window, saved and copied to the clipboard.
- **Editor:** trim on a filmstrip, then export MP4, GIF or WebM at 480/720/1080 px, 10–30 fps and 0.5–4× speed. Save, or Copy to paste straight into Slack, Linear or GitHub.
- **Finder Quick Actions:** right-click any video › Quick Actions › Reel → GIF, Reel → MP4 or Reel → Trim…
- **Local only:** no account, no upload, no analytics. Recordings and screenshots go to `~/Documents/Reel`.

## Requirements

- macOS 15 or later on Apple Silicon
- [Homebrew](https://brew.sh) with `ffmpeg` and `xcodegen`, plus Xcode 16 or later

Reel runs ffmpeg from `/opt/homebrew/bin/ffmpeg`.

## Build

```sh
brew install ffmpeg xcodegen
make install   # builds Release, installs to ~/Applications/Reel.app and registers the Quick Actions
```

Builds are signed ad-hoc by default, so macOS asks for Screen Recording access again after each rebuild. To keep the permission, sign with your own Apple Development identity:

```sh
export DEVELOPMENT_TEAM=<your team ID>   # e.g. in ~/.zshrc
make install
```

On first use Reel asks for **Screen Recording**, **Microphone** (only when the mic is on) and access to **Documents**.

## Tests

```sh
make test
```

The tests encode real clips with ffmpeg, check the Quick Action hand-off, the editor export and pause timing, and render every screen offscreen to `/tmp/reel-snapshots` in light and dark mode. The recording tests need Screen Recording access for Reel.

## Project layout

| Path | What |
|---|---|
| `macos/project.yml` | XcodeGen spec; `macos/Reel.xcodeproj` is generated from it by `make` |
| `macos/Reel/` | The app: menu bar, capture, recorder, editor, ffmpeg converter |
| `macos/QuickAction/` | The Finder Quick Action extension, one target per menu item |
| `macos/ReelTests/` | Unit and snapshot tests |
| `website/` | Static landing page (`make site` deploys it to Cloudflare Pages) |
| `docs/icons/` | App icon, menu bar glyph and wordmark |

## License

MIT, see [LICENSE](LICENSE). Instrument Serif is under the SIL Open Font License ([macos/Reel/Fonts/OFL.txt](macos/Reel/Fonts/OFL.txt)).
