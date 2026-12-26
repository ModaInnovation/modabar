<h1 align="center">
  <img src="Resources/modaBar.png" width="80" alt="modaBar app icon"><br>
  modaBar
</h1>

<p align="center">
  <strong>Free, open-source Bartender &amp; Ice alternative for macOS — hide, search, and organize menu bar icons cleanly on notched MacBooks and external displays.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-blue.svg" alt="License: Apache 2.0"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_(Sequoia)-black.svg" alt="macOS 15+ (Sequoia)">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%2B-0A84FF.svg" alt="Apple Silicon (M1+)">
  <a href="https://github.com/ModaInnovation/modabar/actions/workflows/macos.yml"><img src="https://github.com/ModaInnovation/modabar/actions/workflows/macos.yml/badge.svg" alt="macOS CI Status"></a>
</p>

<p align="center">
  <a href="https://modainnovation.com/modabar"><strong>Website &amp; Interactive Demo</strong></a> ·
  <a href="https://modainnovation.com/downloads/modabar"><strong>Download Page</strong></a> ·
  <a href="https://modainnovation.com/modabar/download">Direct DMG</a> ·
  <a href="https://modainnovation.com/guides/macbook-notch-menu-bar">Notch Menu Bar Guide</a> ·
  <a href="https://github.com/ModaInnovation/modabar/releases/latest">Releases</a> ·
  <a href="README.zh-CN.md" lang="zh-CN">简体中文</a>
</p>

[![Watch modaBar hide, reveal, and organize Mac menu bar icons](https://modainnovation.com/modabar/film-en-v5/poster.jpg)](https://modainnovation.com/modabar#film)

<p align="center">
  <a href="#why-modabar">Why modaBar</a> ·
  <a href="#key-features">Key Features</a> ·
  <a href="#comparison">Comparison</a> ·
  <a href="#requirements--installation">Requirements &amp; Installation</a> ·
  <a href="#permissions--privacy">Permissions &amp; Privacy</a> ·
  <a href="#build-from-source--contributing">Build from Source</a> ·
  <a href="#part-of-moda-innovation-suite">Moda Suite</a>
</p>

---

## Why modaBar

macOS does not provide a second menu bar row, per-display icon rules, or built-in menu bar search. On modern MacBooks and multi-monitor desks, that creates four daily friction points:

- **Notch clipping on MacBooks**: Once status icons reach the camera housing, macOS hides overflow items with no floating bar to access them cleanly.
- **Switching between built-in and external displays**: A tight MacBook layout and a wide desktop monitor need different reveal behavior and icon layouts.
- **Hunting through collapsed icons**: Expanding a crowded bar just to open one menu breaks keyboard flow.
- **Commercial lock-in for a basic utility**: modaBar is native Swift, free, and open source under **Apache 2.0**—no subscription, no account, and no telemetry.

## Key Features

### Three-Section Organization & Dual Display Layouts

Arrange icons visually in **Settings → Menu Bar** (or hold `⌘` and drag directly in the system menu bar in Basic Mode):

| Section | Behavior | Position in Menu Bar |
| --- | --- | --- |
| **Always Visible** | Stays visible at all times | Right of the modaBar arrow |
| **Hidden** | Revealed on click, hover, or shortcut; auto-hides after 15 s by default | Between the double and single dividers |
| **Always Hidden** | Stays out of the bar; accessible via search, the organizer, or **Temporarily Show All Icons** | Left of the double divider |

- **Safe layout editing**: Review pending moves with **Apply Layout / Discard**, undo with `⌘Z`, or recover anytime via **Restore Last Confirmed Layout** and **Restore Original Layout**.
- **Built-in vs. External topologies**: Saves separate **Built-in Layout** and **External Layout** profiles automatically as you dock or undock displays.
- **Configurable defaults**: Choose where newly launched menu bar icons go (**Hidden** by default, **Always Visible**, **Always Hidden**, or **Follow System**).

### Second Menu Bar for Notched MacBooks

- **Floating panel below the notch**: Displays hidden icons cleanly below the MacBook camera housing without colliding with the active app's menus.
- **Single row or Grid layout**: Switch per display between **Single row** (automatically wraps to multiple rows when icons exceed screen width) and **Grid** (`2–16` icons per row, default `5`, in **Full (with names)** or **Compact (icons only)** mode).
- **Flexible icon rendering**: Choose **Original**, **Monochrome**, or **App icons** for the Second Menu Bar and layout editor. **App icons** work without Screen Recording; **Original** and **Monochrome** capture crisp status-bar artwork strictly in local memory.
- **Live numeric readings**: Refreshes once per second while the Second Menu Bar is open, with built-in module recognition for **iStat Menus** (CPU, Memory Pressure, Combined, Network, Temperature, Disks, Battery, Weather, Clock, GPU, Fans—across both standalone and Setapp editions) plus short live metrics (timers, percentages, transfer rates) exposed by other apps.
- **Pin or auto-hide**: Pin the Second Menu Bar open, or let it close automatically on pointer leave (default `400 ms`) or inactivity (`5 / 10 / 15 / 30 / 60 s` or `Never`).

### Per-Display & External Monitor Adaptation

- **Auto reveal per screen**: In **Settings → Show & Hide**, configure each display as **Auto**, **In Menu Bar**, or **Second Menu Bar**. In **Auto** (with full access), notched MacBooks open the Second Menu Bar while external monitors expand inline—automatically falling back to the Second Menu Bar if the active app's menus crowd the bar or macOS triggers overflow.
- **Hover triggers**: Optional **Show icons on hover** with per-display zones (**Arrow**, **Notch** / **Top center**, **Both**, or **Off**), customizable open/leave delays (`250 ms` / `400 ms` defaults), and **Pause hover in full screen** (on by default).
- **External display top styles & notch-app coexistence**: Pick **Invisible**, **Handle**, or **Virtual notch** on external monitors, and choose **Automatic** (pauses top-edge hover while Boring Notch, Droppy, Alcove, MediaMate, NotchNook, DynamicLake, OneNotch, or NotchDrop is running), **Side by side** (shifts the handle and panel right of center), or **Always on**.

### Keyboard-First Search, Shortcuts & Quick Access

- **Instant search across all sections**: Press `⌃⌥F` (or `⌥`-click the arrow) to search Always Visible, Hidden, and Always Hidden icons by English/Chinese name, pinyin, or initials—without unfolding the system menu bar when full access is enabled.
- **Keyboard actions in search**: Press `Return` to open (left-click), `⌘Return` for the right-click context menu, `⌥Return` to toggle an item between **Always Visible** and **Hidden**, or `Esc` to close.
- **Favorites, Recents & Per-Icon Shortcuts**: Star favorites to pin them first in the Second Menu Bar, optionally show up to 3 recent session items or preview newly added hidden icons for 15 seconds, and assign custom global hotkeys to individual icons (including specific iStat Menus modules).

### Menu Bar Spacing & Native Polish

- **Menu bar icon spacing presets**: Switch between **Default**, **Compact**, and **Tight** in **Settings → General → Menu Bar Icon Spacing**, with one-click reset to system default.
- **Built for macOS**: Native Swift / SwiftUI / AppKit, bilingual **English** and **简体中文** UI (**Follow System** or manual switch), automatic daily **Sparkle** update checks, and automatic conflict detection that pauses cleanly when another menu bar manager (Bartender, Ice, or iBar / iBar Pro) is active.

### Keyboard Shortcuts & Gestures

| Action | Default Shortcut / Gesture |
| --- | --- |
| Show or hide icons | `⌃⌥B` or click the menu bar arrow |
| Search all menu bar sections | `⌃⌥F` or `⌥`-click the arrow |
| Open item (left-click) | `Return` in Search or Second Menu Bar |
| Open context menu (right-click) | `⌘Return` in Search (or right-click / Control-click in Second Menu Bar) |
| Toggle Always Visible ↔ Hidden | `⌥Return` in Search |
| Quick-manage item in Second Menu Bar | `⌥` + Right-click |
| Navigate icons | `←` / `→` in Second Menu Bar (`↑` / `↓` also in Grid mode), `↑` / `↓` in Search |
| Close panel | `Esc` |
| Open Settings & quick menu | Right-click (or `⌃`-click) the arrow |
| Switch Settings tabs | `⌘1` through `⌘5` |

All global shortcuts and per-icon hotkeys are customizable in **Settings → Shortcuts**.

## Comparison

Objective comparison of **modaBar** alongside popular macOS menu bar managers:

| Feature | modaBar | Bartender | Ice | Hidden Bar |
| --- | --- | --- | --- | --- |
| **Pricing & License** | Free, open source (Apache 2.0) | Paid commercial (closed source; also on Setapp) | Free, open source (GPL-3.0) | Free, open source (MIT) |
| **Notch Second Bar** | Yes (single row or 2–16 col grid, live readings) | Yes (Bartender Bar below menu bar) | Yes (Ice Bar below menu bar) | No (inline divider only) |
| **External Display Adaptation** | Per-display Auto (inline on monitors, auto-fallback to second bar) + Built-in / External layouts | Presets & trigger rules | Configurable bar reveal behavior | Inline divider across displays |
| **Keyboard Icon Search** | Yes (`⌃⌥F`, name/pinyin/initials, `⌘↩` menu, `⌥↩` toggle) | Yes (built-in search) | Yes (built-in search) | Limited (macOS 27+) |
| **System Requirements** | macOS 15 (Sequoia)+, Apple Silicon | macOS (Intel & Apple Silicon; varies by version) | macOS 14+, Intel & Apple Silicon | macOS 13+ (legacy v1.10 for 10.13–12), Intel & Apple Silicon |

Need Intel Mac or pre-Sequoia macOS support? Consider **Ice** or **Bartender**. Looking for a free, Apache 2.0 native manager tailored to Apple Silicon Macs running macOS 15+ with notched MacBook and external monitor switching? **modaBar** is built for that workflow. See the [MacBook Notch Menu Bar Guide](https://modainnovation.com/guides/macbook-notch-menu-bar) for a full walkthrough.

## Requirements & Installation

### Requirements

- **macOS 15 (Sequoia) or later**
- **Apple Silicon** (M1 or newer)

### Install modaBar

1. **Direct download**: Get the latest DMG from the [modaBar Download Page](https://modainnovation.com/downloads/modabar) ([direct DMG](https://modainnovation.com/modabar/download)) or [GitHub Releases](https://github.com/ModaInnovation/modabar/releases/latest), open it, and drag **modaBar** to **Applications**.
2. **Or install via Moda Hub**: Download [Moda Hub](https://modainnovation.com/downloads) ([direct DMG](https://modainnovation.com/modahub/download)) to install and manage modaBar alongside other Moda Innovation apps.
3. Launch **modaBar** from **Applications**. Click the menu bar arrow to hide or reveal icons, or right-click it to open **Settings…**. If another menu bar manager (such as Bartender, Ice, or iBar Pro) is running, quit it so modaBar can manage the menu bar.

**Updates**: modaBar checks for signed updates daily via Sparkle. Use **Check for Updates…** from the arrow's context menu or open **Settings → Updates**.

## Permissions & Privacy

modaBar runs entirely locally on your Mac with no telemetry (`SUEnableSystemProfiling` disabled) and no network uploads of screen or menu bar data.

- **Basic Mode (zero permissions)**: Hiding and inline revealing via the menu bar divider work immediately with no permission prompts.
- **Menu Bar Access (optional, unlocks full features)**: Enables the Second Menu Bar, visual drag-and-drop organizing, keyboard search, and click forwarding. Check status in **Settings → General → Access**:
  - **macOS 15 – 26**: Enable modaBar in **System Settings → Privacy & Security → Accessibility**.
  - **macOS 27.0 – 27.2**: Enable modaBar in **Device Control & Data Access**.
  - **macOS 27.3+**: Add modaBar under **System Settings → Privacy & Security → System & App Protection Override** ([Apple permission documentation](https://support.apple.com/en-us/149699)).
- **Screen Recording (optional)**: Used only when you select **Original** or **Monochrome** icon style in the Second Menu Bar and organizer. Captured images stay strictly in memory. **App icons** mode requires no Screen Recording permission.
- **Local diagnostics**: Diagnostic exports omit screenshots, search queries, and menu bar text so you can inspect archives before sharing.

## Build from Source & Contributing

### Build Locally

Requirements: an **Apple Silicon Mac** with Xcode / Swift 6.0 developer tools and macOS SDK installed.

```bash
git clone https://github.com/ModaInnovation/modabar.git
cd modabar

# Run unit tests
bash Tests/run.sh

# Prepare local build signing identity (first build only)
./setup-signing.sh

# Build app bundle & package (downloads and SHA-256 verifies Sparkle)
./build.sh
```

- Signing materials default to `~/agent-output/secrets/modaBar/build` and build artifacts to `~/agent-output/apps/modaBar`. Override them with `MODABAR_SIGNING_DIR` and `MODABAR_OUTPUT_DIR`, or pass an existing identity via `MODABAR_SIGN_IDENTITY`.
- For interactive panel and click-forwarding verification on a test Mac with Menu Bar Access granted, launch the local build and run `bash Tests/live-menu.sh` while leaving the pointer and keyboard idle.

### Contributing & License

Issues and pull requests are welcome on [GitHub](https://github.com/ModaInnovation/modabar).

modaBar is licensed under the [Apache License 2.0](LICENSE). Other product names mentioned above are trademarks of their respective owners; Moda Innovation is not affiliated with them.

## Part of Moda Innovation Suite

modaBar is part of the [Moda Innovation](https://modainnovation.com) suite of free, open-source native macOS utilities:

| App | Purpose | Links |
| --- | --- | --- |
| **modaBar** | Menu bar manager for notched MacBooks & external displays | [Website](https://modainnovation.com/modabar) · [GitHub](https://github.com/ModaInnovation/modabar) |
| **modaShot** | Native screen capture & annotation | [Website](https://modainnovation.com/modashot) · [GitHub](https://github.com/ModaInnovation/modashot) |
| **modaTile** | Native window tiling & layout manager | [Website](https://modainnovation.com/modatile) · [GitHub](https://github.com/ModaInnovation/modatile) |
| **modaPaste** | Fast local clipboard history manager | [Website](https://modainnovation.com/modapaste) · [GitHub](https://github.com/ModaInnovation/modapaste) |
| **modaNitor** | Native system & process monitor | [Website](https://modainnovation.com/modanitor) · [GitHub](https://github.com/ModaInnovation/modanitor) |
| **modaClean** | Mac & AI-agent storage cleanup utility | [Website](https://modainnovation.com/modaclean) · [GitHub](https://github.com/ModaInnovation/modaclean) |
| **Moda Hub** | Unified installer for the Moda suite | [Downloads](https://modainnovation.com/downloads) |

Explore all apps at [modainnovation.com](https://modainnovation.com) or on [GitHub](https://github.com/ModaInnovation).
