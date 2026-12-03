# Peter the Pill (ResourcePill)

A tiny, always-on-top pill for Windows, and a notch for Mac. It shows your system stats, controls your music, and records and transcribes meetings on your own computer.

![Glass pill with clock](docs/glass-pill.png)

## Install

| | Windows | Mac |
|---|---|---|
| **How** | Download one file | Build it with one command |
| **Needs** | Windows 10 or 11 (64-bit) | macOS 26 or newer; tested on Apple Silicon |
| **Jump to** | [Windows](#install-on-windows) | [Mac](#install-on-mac) |

### Install on Windows

1. Download **ResourcePill.exe** from the **[latest release](https://github.com/Clyde369/ResourcePill/releases/latest)** (under **Assets**).
2. Double-click it. There is nothing else to install.
3. If Windows SmartScreen warns about an unknown app, click **More info → Run anyway**.

Everything it needs is inside that file and unpacks itself to `%LOCALAPPDATA%\ResourcePill` the first time. It then updates itself.

**Close it:** `ResourcePill.exe --quit`. **Uninstall:** close it, then delete the exe and `%LOCALAPPDATA%\ResourcePill`. Your recordings in `Documents\ResourcePill` stay.

### Install on Mac

There is no download for Mac yet, so your Mac builds it. This needs an internet connection and a few minutes the first time. Open **Terminal** and do these in order:

1. **Apple's command line tools** (skip if you have them; Xcode itself is not needed):
   ```sh
   xcode-select --install
   ```
   Wait for the installer window to finish.
2. **Rust** (skip if `cargo --version` works):
   ```sh
   curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
   . "$HOME/.cargo/env"
   ```
3. **Get the code and build it:**
   ```sh
   git clone -b mac-notch-native https://github.com/Clyde369/ResourcePill.git ResourcePill-mac
   cd ResourcePill-mac/notch
   ./run.sh --no-open
   ```
4. **Put it in Applications and open it:**
   ```sh
   pkill -x ResourcePill; sleep 2
   rm -rf /Applications/ResourcePill.app
   cp -R target/ResourcePill.app /Applications/
   open /Applications/ResourcePill.app
   ```
   The first line closes an older copy if one is running.

Point at the notch to open it, or press `Ctrl+Option+N`.

**Pick your features first.** On the first start the pill opens on **Settings → Features**: tick what you want, then press **Start the pill**. The clock, CPU, memory, disk and battery are always there; everything else is optional, and anything off doesn't run at all:

| Feature | What it needs |
|---|---|
| Music | Nothing (macOS asks to control your music app) |
| Meetings | The microphone; about 2.6 GB of models, downloaded once |
| Menu bar icons | Accessibility permission |
| Paseo agents, Ask Claude or GPT | The [Paseo](https://paseo.sh) app, signed in to Claude or Codex |
| Slack | Sign in to your workspace |
| Kuumba telemetry | Your telemetry server's address and an operator token |
| Home server | A Linux server you can SSH into with a key: its address and user |
| Minecraft server, God Mode | That server running `homelab/minecraft/kc` (see `homelab/minecraft/install.sh`) |
| Windows PC stats | ResourcePill on the PC with *Share stats with my Mac* on, and its pairing code |

Server addresses and names are typed in on that page and stay on your Mac. Change anything later in the same place.

- **First recording** downloads about 560 MB of speech models, once. **The first summary** downloads about 2.6 GB, once. Transcripts and summaries are made on your Mac.
- **Start at login:** Settings → General → Open at login.
- **Paseo, Claude and GPT (optional):** install [Paseo](https://paseo.sh) and sign in to Claude or Codex there. The Paseo and Ask pages then work; no API keys. What you send on those pages goes to that provider.
- **Updates are automatic.** The pill watches this branch on GitHub. When something new is pushed it pulls it into `ResourcePill-mac`, builds it in the background at low priority, and restarts into it when you're not recording (if the new version doesn't start, it puts the old one back). See or change this in Settings → General → Updates; **Check now** looks straight away instead of within 30 minutes. It never overwrites files you changed yourself in `ResourcePill-mac`; keep that folder where you cloned it.
- **Quit:** Settings → General → Quit. **Uninstall:** quit, then delete `/Applications/ResourcePill.app` and `~/Library/Application Support/ResourcePill` (the models). Your recordings in `Documents/ResourcePill` stay.

The rest of this page describes the Windows app.

## How it works on Windows

### 1. Install

See [Install on Windows](#install-on-windows).

### 2. First launch: it gets transcription ready by itself

The required speech models (about 570 MB, once) start downloading straight away. The strip under the pill shows progress.

![First launch downloading](docs/screens/first-launch.png)

### 3. The setup guide

A short guide opens with it. You can reopen it any time from **⚙ → Transcription → Setup guide**.

| Welcome | Speech to text |
|---|---|
| ![Guide: welcome](docs/screens/guide-1-welcome.png) | ![Guide: speech to text](docs/screens/guide-2-speech.png) |
| **Meeting summaries** | **Your recordings** |
| ![Guide: meeting summaries](docs/screens/guide-3-summaries.png) | ![Guide: recordings folder](docs/screens/guide-4-recordings.png) |
| **Getting ready** | |
| ![Guide: download checklist](docs/screens/guide-5-download.png) | |

- **Speech to text**: local (free, private) or Gemini with your own API key.
- **Your recordings**: pick where recordings and transcripts are saved (**Change folder…**). Change it later in **⚙ → Transcription → Recordings folder…**

### 4. Record with one press

Press **●** on the pill (or `Ctrl+Alt+R`). If the models are still downloading, it waits and starts recording by itself when they're ready.

| Pressed while downloading | Ready |
|---|---|
| ![Record pressed while downloading](docs/screens/record-pressed.png) | ![Ready to record](docs/screens/ready.png) |

While recording, the live transcript appears under the pill with each speaker labelled:

![Live transcript](docs/screens/recording.png)

### 5. Find your transcripts

Every recording, transcript and summary is in one window:

- **⚙ (gear on the pill) → Recordings**, or
- after a meeting, click the strip under the pill.

The files are also in your recordings folder (default `Documents\ResourcePill\Recordings`).

## Features

| Music player (any app: Spotify, YouTube, …) | Volume mixer |
|---|---|
| ![Music player](docs/screens/music-player.png) | ![Volume mixer](docs/screens/mixer.png) |

- **Music**: play/pause, previous/next and progress right on the pill. Click the song for the full player, with volume. No sign-in, it uses Windows media controls.
- **Volume mixer**: every app's volume in one place. Click the speaker icon on the pill.
- **Shopping lists** (`Ctrl+Alt+L`, or **⚙ → Shopping lists**): lists with quantities, prices and running totals (list total, in the trolley, still to get, budget), and a calculator that understands `3*24.99 - 10%` (a price box takes sums too). **Compare prices with AI** asks Gemini, with Google Search, for current prices at shops in your country and shows the cheapest per item and per shop; use a free key from aistudio.google.com/apikey (⚙ → AI & API keys). If your key has no search quota, you get clearly marked estimates instead. While browsing, **List** shows it beside the page, and **Add** puts what you are looking at on it: drag a box around an item (or highlight it first; Enter uses the page's own product). The shop's product data gives the exact name and price when there is any; otherwise Gemini Flash-Lite reads it (free key), or your local Qwen 3.5 4B when Gemini is busy, and the shop comes from the address. Copy the list, send it to WhatsApp (to yourself: it is on your phone), email it, or paste it into Google Keep. Saved in `%APPDATA%ResourcePillists.json`.
- **Watch & browse under the pill** (`Ctrl+Alt+Y`, or **⚙ → Watch & browse under the pill**): a small browser docked under the pill that follows it around. Paste a YouTube or Twitch link and it plays in the player, with live chat beside or over the video. Or type any address or a search; sites you sign in to stay signed in. A YouTube or Twitch link already on the clipboard plays straight away. Drag its edges to resize. To keep it out of the way: make it see-through, turn on **Ghost** (clicks go through it and it fades while the mouse is over it; `Ctrl+Alt+G` turns it on and off from anywhere, or hold `Ctrl` over it to use it), or hide it with `Ctrl+Alt+Y` while the sound keeps playing. YouTube videos that only allow playing on YouTube open YouTube's own page, showing just the player. Full screen fills just the window. **Tabs** like a normal browser (`Ctrl+T` new, `Ctrl+W` close, `Ctrl+Tab` next, middle-click closes), restored next time, and light on memory: only the tab on screen is loaded; a background tab playing sound stays on in the background, and every other one is unloaded until you click it. Ad blocker or other browser extensions: put the unpacked extension folder (e.g. uBlock Origin's `uBlock0.chromium`) in `%LOCALAPPDATA%\ResourcePill\extensions`; it loads the next time the window opens, and deleting the folder turns it off. Uses Microsoft Edge WebView2, which is built into Windows 11.
- **Lower music when people talk**: when someone speaks on Discord, a call or a video, your music dips smoothly and comes back after. Optional AI voice detection runs on your PC. A badge on the pill shows which app it's lowering for.

  ![Auto-lower badge](docs/screens/auto-lower.png)

- **Cover colours**: the pill picks up a moving gradient from the song cover.

  ![Cover colours](docs/screens/cover-colours.png)

- **Keyboard status**: shows whether your keyboard is connected by Bluetooth, by cable, or disconnected.

  ![Keyboard over Bluetooth](docs/screens/keyboard.png)

- **Explain mode**: highlight text anywhere and ask Peter to explain or search it (local or Gemini).
- **Edge tuck**: drag the pill against a screen edge to tuck it away, tap the edge to bring it back.
- **Updates**: the pill checks GitHub shortly after it starts and every 6 hours, and installs a new version by itself when nothing would be interrupted (not recording, no download running, no browser tab playing sound); the pill restarts in a moment and your browser tabs come back. **⚙ → Check for updates** checks now; **Install updates automatically** turns the automatic part off. A copy running from a folder with `ResourcePill-Scribe.exe` beside it (a developer setup) is updated by hand.
- **Accurate stats**: Task Manager's own data sources. Top 3 apps for CPU, RAM, GPU and disk; temperatures for GPU and NVMe (CPU and SATA in admin mode).
- **Views**: pill, vertical capsule when docked to a side, or a card with 60-second graphs (double-click).
- **Themes**: Graphite, Midnight, OLED, Glass, Frost, Light, Sunset, Mono.
- **Performance**: High / Medium / Low and 15–60 fps. Low uses almost nothing and turns off animations.

| Card | Docked to a side | Settings |
|---|---|---|
| ![Card view](docs/screens/card.png) | ![Vertical capsule](docs/screens/vertical.png) | ![Settings](docs/screens/settings.png) |

## Use

- Drag to move: it snaps to edges, corners and centre, and never leaves the screen.
- Double-click switches between the pill and the card.
- `Ctrl+Alt+M` or the tray icon hides and shows it. Click the gear or right-click for settings.
- **Admin mode** (settings) adds CPU and SATA temperatures. It asks for administrator rights once, then starts at login through a scheduled task.
- `ResourcePill.exe --quit` closes a running copy.

## Build on Windows

Requires Rust (MSVC toolchain) on Windows 10/11.

```
cargo build --release
```

`target\release\resource-pill.exe --make-bundle "Peter the Pill.exe"` packs the app and the transcription helper into one exe.
To publish an update that running copies offer under **New update available** (they check about once a day):
1. Bump `version` in the root `Cargo.toml` (e.g. `0.2.0`), then `cargo build --release --workspace` and `--make-bundle ResourcePill.exe`.
2. Create a GitHub release tagged `v0.2.0` (same number, with a `v`) and attach that `ResourcePill.exe`. Don't mark it a pre-release.
3. The app installs it only if its SHA-256 matches the digest GitHub shows for the asset, so upload the exact file.

`resource-pill.exe --snapshots <folder>` renders every view to PNGs (that's how the screenshots above are made).

CPU temperature needs the [AMD Ryzen Master SDK](https://www.amd.com/en/products/software/ryzen-master.html) installed (`C:\Program Files\AMD\RyzenMasterSDK`) when building and running. Without it the app works normally, just without CPU temperature. No AMD files are included in this repository.

## License

[MIT](LICENSE)
