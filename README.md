<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="Ledge app icon" />
</p>

<h1 align="center">Ledge</h1>

<p align="center">
  <strong>A native, Windows-style taskbar, app launcher, edge window snapping, top-right window controls, and keep-awake lock screen for macOS.</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README_zh.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13.0%2B-0071E3?style=flat-square&logo=apple" alt="macOS 13+" />
  <img src="https://img.shields.io/badge/Swift-5.10%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.10+" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-2EA44F?style=flat-square" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" />
</p>

---

## Overview

**Ledge** brings familiar **Windows-style desktop ergonomics** to macOS in a single lightweight native AppKit app — combining a bottom taskbar, Start-style app launcher, top-right minimize/maximize/close controls, edge snapping, drag-to-restore, and a Windows-style keep-awake privacy lock screen under one unified event-driven service.

Maximized and snapped windows always fit cleanly above the taskbar, remember their pre-maximize and pre-snap dimensions, and never overlap the bar.

## Features

### Windows-Style Bottom Taskbar
- **Left-aligned, app-grouped icon bar** where pinned apps stay in fixed slots and running unpinned apps appear in stable order.
- **Fitts's Law edge & corner hit targets**: every taskbar icon spans the full bar height down to the bottom screen pixel with seamless inter-icon hit areas; the bottom-left corner opens the launcher and the bottom-right corner toggles Show Desktop.
- **Smooth continuous drag-to-reorder** for pinned icons with real-time sliding neighbor animations.
- **Clear running-state indicators & Dock badges**: wide accent pill for the active app, bright indicator for open background apps, subtle pill for minimized apps, stacked multi-window plates, and live unread badge counts synced from the Dock.
- **Hover window previews & right-click jump lists**: hover any running app to switch, minimize, maximize/restore, or close individual windows; right-click for window lists, pin/unpin, close all windows, or quit.
- **Full-screen aware & customizable**: automatically hides on native macOS full-screen Spaces; adjustable bar height (`36–56 pt`), auto-hide, optional right-side clock with a **seconds toggle**, and a bottom-right **Show Desktop** corner.

### Start-Style App Launcher
- **Independent pinned grid**: launcher pins and taskbar pins are stored and managed separately.
- **Instant search & one-click launch** across installed apps (supports localized names, English names, and bundle IDs) with smooth keyboard navigation and dedicated per-row pin buttons.
- **A–Z grouped All Apps** virtualized list, **Recommended** recent apps and files, quick folder shortcuts, and a **floating acrylic Power menu** (Privacy Lock Screen, System Lock, Sleep, Restart, Shut Down).

### Top-Right Window Controls, Edge Snapping & Drag-to-Restore
- **Windows-style top-right window buttons** (toggleable in Settings, menu bar, or taskbar context menu): floating minimize, maximize/restore, and close buttons rendered as a separate overlay without modifying app contents (automatically adopts macOS 26 Liquid Glass when built with Xcode 26 / Swift 6.2+).
- **Windows-style edge snapping**: drag any resizable window to the **top edge** to maximize, **left/right edges** for half-screen tiling, or **screen corners** for quarter-screen tiling — strictly bounded above the bottom taskbar.
- **Drag-to-restore from maximized or snapped windows**: drag down from the empty title bar to smoothly restore the window's saved size under your cursor, while passing tabs, toolbars, buttons, text fields, and double-clicks straight through to the app (works with native AppKit, Chromium/Chrome, and Electron apps).
- **Full-visible window avoidance & native tiling toggle**: automatically keeps desktop-filling windows clear of the bottom taskbar (while hiding the bar for true full-screen Spaces), plus an option to disable macOS native edge-drag tiling from Settings.

### Windows-Style Privacy Lock Screen (Keep-Awake)
- **Clean, richly customizable multi-monitor lock screen** (`⇧⌘L` customizable global hotkey, menu bar, or launcher power menu): choose between **system wallpaper**, **custom image**, **minimal dark gradient** (5 curated themes or custom base & glow colors), or **solid color**; adjust **blur & dim sliders**, **clock layout** (top center / center / bottom-left), **font style & size**, independent **date & seconds toggles**, and an optional toggleable status pill (off by default).
- **Zero-leakage in-window Windows-style sign-in**: stays strictly above the Dock, Menu Bar, taskbar, window controls, and all applications throughout both locking and authentication, with an inline sign-in view supporting **Touch ID / Apple Watch** (`LocalAuthenticationEmbeddedUI`) paired with either an **independent 6–16 character unlock PIN** (salted PBKDF2-HMAC-SHA256 hash — never touches your macOS system password) or your **macOS login password** (`OpenDirectory`).
- **Keeps displays & background tasks awake** via `IOPMAssertion` (`PreventUserIdleDisplaySleep`) so agents, builds, and downloads continue uninterrupted while you step away.
- **Input & shortcut protection**: blocks accidental keyboard/mouse input while locked and blocks app-switching, Spotlight, and Mission Control shortcuts during sign-in, while always preserving macOS emergency escapes (`⌘⌥Esc`, `⌃⌘Q`).

### Bilingual UI (i18n)
- Automatically follows macOS system language (**English** and **Simplified Chinese**), with a live **Language** switcher in **Settings → Appearance**.

### First-Run Onboarding & Native Dock Helper
- **Guided initial setup**: on first launch (or anytime from the menu bar / Settings), Ledge walks you through Accessibility permission, optional Full Disk Access, and disabling native edge tiling.
- **One-click macOS Dock adjustment**: optionally move the native macOS Dock to the **left or right side with auto-hide enabled** so it never overlaps the bottom taskbar — your previous Dock settings are backed up automatically and can be restored with one click.

## Quick Interaction Guide

| Action | Behavior |
| --- | --- |
| **Left-click** taskbar icon | Launch pinned app, switch to app, toggle minimize on active single window, or open preview flyout for multi-window apps |
| **Shift + Left-click** taskbar icon | Open a new window for the app |
| **Middle-click** taskbar icon | Close window (or open new window — configurable in Settings) |
| **Right-click** taskbar icon | Jump list (switch windows, minimize/maximize, pin to taskbar/launcher, close/quit) |
| **Drag** pinned taskbar icon | Smoothly reorder pinned apps continuously |
| **Drag file** over taskbar icon | Spring-load and bring the target window to the front |
| **Drag window** to screen top / sides / corners | Snap to maximize, left/right half, or quarter screen above the taskbar |
| **Drag down** from maximized / snapped title bar | Restore saved window size under the cursor |
| **Click** bottom-right corner sliver | Toggle Show Desktop (minimize all / restore) |
| **`⇧⌘L`** (customizable) | Lock screen while keeping background tasks & display awake (unlock with Touch ID / password) |

## Requirements

- **macOS 13.0+** (Apple Silicon & Intel)
- **Xcode / Swift 5.10+** (Swift 6.2+ / macOS 26 SDK enables native Liquid Glass controls automatically)
- **Accessibility permission** (required to observe and manage windows)
- **Optional permissions**:
  - *Full Disk Access*: recommended if you want Recent Files in the launcher without per-folder macOS prompts.
  - *Automation (System Events)*: used only by Sleep / Restart / Shut Down in the launcher power menu.

## Build & Install

```bash
git clone https://github.com/OEOTYAN/Ledge.git
cd Ledge
./script/build_and_run.sh run
```

Available script modes:

```bash
./script/build_and_run.sh run              # Build release .app, sign, install to ~/Applications/Ledge.app, and launch
./script/build_and_run.sh build            # Build outputs/Ledge.app without installing or launching
./script/build_and_run.sh launch           # Restart the installed copy without rebuilding
./script/build_and_run.sh install-login    # Register LaunchAgent to start at login
./script/build_and_run.sh service-status   # Inspect LaunchAgent and running process status
./script/build_and_run.sh uninstall-login  # Remove LaunchAgent
swift test                                  # Run LedgeCore unit test suite
```

### Code Signing & Bundle ID

By default, `build_and_run.sh` signs with the first available code-signing identity in your local Keychain (falling back to ad-hoc `-` if none exists). Using a consistent development certificate preserves macOS Accessibility authorization across rebuilds.

```bash
# Optional overrides:
LEDGE_SIGN_IDENTITY="-" ./script/build_and_run.sh build
LEDGE_BUNDLE_ID="com.example.Ledge" ./script/build_and_run.sh run
```

To regenerate the app icon from vector code:

```bash
swift script/generate_icon.swift script
```

## Architecture

Ledge is written in pure Swift + AppKit with **zero third-party dependencies**:

- `Sources/LedgeCore` — Pure, AppKit-free domain logic tested independently via `swift test`:
  - `WindowGeometry.swift` — Multi-display usable-frame calculation, Dock/taskbar reservation, drag-restore geometry, and edge-snap zones.
  - `WindowSession.swift` — Per-window state machine preserving normal/maximized/snapped frames and revision-checked frame operations.
  - `TitlebarInput.swift` — Accessibility ancestry hit policy and 4 px drag-vs-click gesture state machine.
  - `TaskbarCore.swift` — Taskbar configuration model, Dock layout snapshot model, app-grouping planner, title sanitizer, and responsive tile layout.
  - `LockScreenCore.swift` — Lock screen configuration, hotkey matching, state machine, and authentication shortcut filtering.
- `Sources/Ledge` — Native macOS runtime & UI:
  - `WindowService.swift` / `WindowObservation.swift` / `WindowEnvironment.swift` / `AccessibilityAccess.swift` — Event-driven `AXObserver` tracking, fast 60 Hz drag path, Dock badge reader, and unified window actions on a serial worker queue.
  - `MouseInputObservation.swift` — Session `CGEventTap` handling maximized/snapped titlebar drag-to-restore while forwarding clicks verbatim.
  - `WindowControlsPanel.swift` — Floating top-right minimize/maximize/close panel.
  - `LockScreenController.swift` — Multi-display `.screenSaver`-level lock overlay, inline Windows-style Touch ID / password authentication, input blocking, and `IOPMAssertion` keep-awake management.
  - `OnboardingWindow.swift` — First-run setup guide with live permission status and reversible macOS Dock side-hide helper.
  - `TaskbarPanel.swift` / `TaskbarFlyoutPanel.swift` / `StartMenuPanel.swift` / `TaskbarSettingsWindow.swift` / `TaskbarStore.swift` — Taskbar, hover window cards, snap preview, app launcher & floating power menu, tabbed settings UI, and persistence.

## Technical Notes

- Frame adjustments temporarily suspend `AXEnhancedUserInterface` when appropriate and restore the previous state once the adjustment or drag completes.
- Window identity resolves `CGWindowID` via `dlsym` for `_AXUIElementGetWindow` with a geometry fallback when unavailable. Because of Accessibility APIs and this private symbol, Ledge is intended for direct distribution outside the Mac App Store.

## License

MIT License — see [LICENSE](LICENSE).
