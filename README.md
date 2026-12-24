<h1 align="center">
  <img src="Resources/modaBar.png" width="80" alt=""><br>
  modaBar
</h1>

<p align="center">
  <strong>A native menu bar manager for Mac</strong><br>
  Apple silicon · macOS 15 or later · Free and open source
</p>

<p align="center">
  <a href="https://modainnovation.com/modabar/download"><strong>Download for Mac</strong></a> ·
  <a href="https://modainnovation.com/downloads/modabar">Download page</a> ·
  <a href="https://modainnovation.com/modabar">Try the interactive demo</a> ·
  <a href="https://modainnovation.com/modabar#film">Watch the film (32s)</a> ·
  <a href="https://github.com/ModaInnovation/modabar/actions/workflows/macos.yml">Build history</a> ·
  <a href="README.zh-CN.md" lang="zh-CN">简体中文</a>
</p>

Looking for a free, open-source **Bartender alternative**? See [how modaBar compares with Bartender and Ice](https://modainnovation.com/guides/macbook-notch-menu-bar). It’s part of Moda, a free and open-source [Setapp alternative](https://github.com/ModaInnovation).

[![Watch modaBar hide, reveal and organize Mac menu bar icons.](https://modainnovation.com/modabar/film-en-v5/poster.jpg)](https://modainnovation.com/modabar#film)

Click the arrow to hide icons. Click the same arrow again to bring them back. In **Settings → Menu Bar → Organize Icons**, drag Focus to **Always Visible** and Displays to **Always Hidden**. Focus stays in view when you collapse the menu bar. Press **⌃⌥F** to find Displays in search.

[Installation and updates](#installation-and-updates) · [Keyboard shortcuts](#keyboard-shortcuts) · [Displays and the Second Menu Bar](#displays-and-the-second-menu-bar) · [Menu bar access](#menu-bar-access) · [Build from source](#build-from-source)

## Installation and updates

1. Download the latest DMG from the [website](https://modainnovation.com/modabar/download) or [GitHub Releases](https://github.com/ModaInnovation/modabar/releases/latest), open it, and drag **modaBar** to **Applications**.
2. Open modaBar from **Applications**. If macOS blocks the first launch, go to **System Settings → Privacy & Security** and choose **Open Anyway** for modaBar.
3. Click the menu bar arrow to show or hide icons. Right-click it to open Settings. If iBar Pro is running, quit it to let modaBar manage the menu bar.

**Language.** Go to **Settings → General → Language** and choose **Follow System**, **简体中文**, or **English**. The change takes effect immediately and persists across launches. Follow System uses the first Chinese or English entry in your preferred languages and falls back to English.

Since version 0.1.1, modaBar checks for updates daily by default using Sparkle. Right-click the arrow and choose **Check for Updates…** or go to **Settings → Updates**. Choose **Install and Relaunch** to download, verify, and install an update. If you’re using 0.1.0, install a newer DMG manually once.

## Organize icons

Choose **Organize Icons** in **Settings → Menu Bar**. Drag an icon to reorder it or right-click to move it to another section. Click **Done** to finish and hide the icons. In Basic Mode, hold ⌘ and drag icons directly in the system menu bar.

| Section | When icons appear | Position in the system menu bar |
| --- | --- | --- |
| Always Visible | During normal use | Right of the arrow |
| Hidden | When you click the arrow, for 15 seconds by default | Between the double and single dividers |
| Always Hidden | In search, in the layout editor, or when showing all icons temporarily | Left of the double divider |

If an icon goes missing, right-click the arrow and choose **Temporarily Show All Icons**. Both hidden sections open with their saved order intact. Click the arrow, press Esc, or click outside the menu bar to close them. They also close after 15 seconds of inactivity. macOS may still place icons in its overflow menu when space is limited.

- modaBar remembers your initial layout. Undo the last arrangement or restore the original layout in the editor. New icons go to Hidden by default. You can change this in the editor. A lock marks a fixed item or one that modaBar can’t uniquely identify.
- Arrange iStat Menus modules individually. When you switch between the Setapp and standalone editions, modaBar matches recognized modules to their saved positions. If you run both editions, it manages their icons separately.
- Choose **Original**, **Monochrome** or **App icons** in **Settings → Menu Bar → Icon style** or **Organize Icons**. Both controls set the style for the editor and Second Menu Bar. For original menu bar icons, choose **Grant Access…** to allow Screen Recording. Images stay in memory on your Mac. App icons work without this permission. The second bar keeps distinct symbols and live readings for iStat Menus modules.

### Favorites and quick access

In **Organize Icons**, hover over an icon and click the star or right-click and choose **Add to Favorites**. Use the arrows to reorder favorites. They stay on the left in a single row and come first in a grid. Items in Always Hidden stay out of the second bar.

Right-click an icon and choose **Set Shortcut…**, or go to **Shortcuts → Choose Icon…**. Release the recorded keys to open the running menu item. You can favorite and bind individual iStat Menus modules such as CPU and Network. Ambiguous items cannot be bound. Press Escape to cancel recording or Delete to clear a binding. Search accepts names, pinyin, and initials.

The optional recent section shows up to three hidden items used during this session. Turning it off clears the list. You can also preview new hidden icons for 15 seconds. Both options are off by default. Use **Restore Last Confirmed Layout** in the editor to recover a saved arrangement.

## Keyboard shortcuts

| Action | Shortcut or gesture |
| --- | --- |
| Show or hide icons | ⌃⌥B or click the arrow |
| Search all sections | ⌃⌥F or Option-click the arrow |
| Select an icon | ← or → in the Second Menu Bar, ↑ or ↓ in search |
| Open or close | Return to open, Esc to close |
| Switch settings pages | ⌘1 through ⌘5 |

Change global shortcuts in **Settings → Shortcuts**. Under **Settings → Menu Bar**, adjust the automatic hiding delay or enable **Show icons on hover**.

## Displays and the Second Menu Bar

With **Show icons on hover** enabled, choose **Arrow**, **Notch** or **Top center**, **Both**, or **Off** for each display. The arrow follows the display’s reveal mode. In Auto with full access, resting the pointer on the notch or at the top center of an external display opens the second bar after 250 ms. It hides 400 ms after you leave. Click the pin to keep it open. Adjust either delay in **Settings → Menu Bar**. Hover pauses on full-screen displays by default.

External displays offer **Invisible**, **Handle**, and **Virtual notch** styles. **Automatic** pauses the top edge while a recognized app such as Boring Notch, Droppy, or Alcove is running. **Side by side** moves the handle and bar to the right of center. **Always on** keeps the center available. Each display has its own compatibility setting.

Choose **Auto**, **In Menu Bar**, or **Second Menu Bar** in **Settings → Displays**. With multiple displays connected, click the display name at the top to switch screens. With full access, Auto opens the second bar below the camera on a notched MacBook. On external displays, icons expand inline until the active app’s menus take up too much room or the system shows the overflow control. A manual selection takes precedence. Shortcuts follow the pointer.

Under **Second bar layout**, choose **Single row** for horizontal scrolling or **Grid** for 2–16 icons per row. The grid defaults to 5 columns and **Full (with names)**. Choose **Compact (icons only)** to see names and live readings on hover. The grid fits narrower screens and scrolls vertically as needed. Navigate with the arrow keys and open with Return. Each display remembers its layout, column count, and display mode.

Right-click the arrow and choose **Second Menu Bar** to open it temporarily. Scroll horizontally using a mouse or trackpad, or click the magnifying glass to search all sections.

With full access, the second bar and search share the last known icons, so opening search keeps the system bar folded. If an app recreates an icon, click **Refresh Icons** in either panel. A manual refresh or a search with per-app access briefly expands the system bar to read the current items.

When you click, right-click, or Control-click an icon, modaBar briefly expands the system menu bar, locates the original icon, forwards the click, and returns the pointer. The bar folds away when the menu closes. Hold Option or Shift until the menu opens. macOS 27 checks the current keyboard state and releasing a modifier early may cancel the click.

On macOS 27, **More Icons** can stack several items at the same position. modaBar keeps identifiable items in the second bar and opens the overflow control to verify the target before clicking. If the system omits an icon’s coordinates, a regular click may still work through its accessibility action. For a right-click or an item that can’t be located, open **More Icons** directly.

While the second bar is open, modaBar reads the values exposed by iStat Menus once per second. **Combined** shows CPU usage and memory pressure when both are available. Short timers, percentages, and transfer rates from other apps also update. Image-only icons show the last captured artwork.

## Menu bar access

Check your access level in **Settings → General → Access**. Basic hiding works immediately. Full access lets modaBar control your Mac and all apps, including newly installed apps in most cases. It uses this permission to read and arrange icons and open the menus you select.

- **macOS 27.3 and later.** Open **System Settings → Privacy & Security → System & App Protection Override**. Click **+** and choose modaBar from Applications. For full access, choose **Bypass System Protections**, review and confirm each permission, then click **Allow System & App Protection Override** and authenticate.
- **Selected apps.** Search shows the items macOS allows modaBar to read. To switch to full access, remove the existing modaBar entry and add it again. [Apple’s guide to these permissions](https://support.apple.com/en-us/149699)
- **macOS 27.0 through 27.2.** Enable modaBar in **Device Control & Data Access**. On earlier versions, use **Accessibility**.

If you opened the access guide from search, keep it open while granting permission. Search resumes on the original display. Reopen modaBar if macOS asks you to restart it.

## Build from source

On an Apple silicon Mac, install Xcode 26.3 or newer developer tools with the macOS 26 SDK. Run these commands from the repository root. The first build downloads Sparkle 2.11.0 and verifies its SHA-256 digest.

```bash
bash Tests/run.sh
./setup-signing.sh
./build.sh
```

`setup-signing.sh` creates a dedicated self-signed identity. Run `./build.sh` for subsequent builds. Signing materials default to `~/agent-output/secrets/modaBar/build` and build products to `~/agent-output/apps/modaBar`. Override these with `MODABAR_SIGNING_DIR` and `MODABAR_OUTPUT_DIR`. Set `MODABAR_SIGN_IDENTITY` to use an existing signing identity.

On a test Mac with Accessibility access, launch the local build, select **Second Menu Bar**, and hide the icons. Run `bash Tests/live-menu.sh` for 1,000 offscreen panel and target-matching cycles followed by live tests with two temporary menu bar icons. The tests cover changing readings, recreated icons, left-click, right-click, and Control-click. Leave the pointer and keyboard idle during the live tests.

## Releases

GitHub Actions builds and tests pushes and pull requests in parallel, then uses temporary credentials to verify packaging, update signatures, and version ordering. Verified main-branch binaries are kept for seven days. You can also start a packaging rehearsal manually.

Once the main-branch checks pass, push an increasing `vMAJOR.MINOR.PATCH` tag on the verified commit. The release workflow checks the tag and main-branch history. It reuses a verified binary only from a successful main-branch run in the same repository at the same commit with a matching digest. Otherwise it runs the tests and compiler again.

The first release uses the version in `Resources/Info.plist`. Later releases use the tag and increment the build number in the previous signed feed, keeping the project’s build number if it’s higher. The workflow signs the app with the project certificate and signs the DMG and `appcast.xml` with a separate Ed25519 key. It verifies the uploaded draft assets before publishing.

The `macos-release` environment is restricted to version tags and uses `MODABAR_KEYCHAIN_BASE64`, `MODABAR_KEYCHAIN_PASSWORD`, and `SPARKLE_PRIVATE_KEY`. For independent distribution, configure your own update feed and public key, then change the repository ID and download URLs in the workflow.

## License

[Apache License 2.0](LICENSE)

Other product names are trademarks of their owners. Moda Innovation isn’t affiliated with them.
