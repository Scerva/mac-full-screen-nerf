# GreenButton

A macOS menu bar app that makes the green window button maximise windows instead of entering full-screen mode. Option-click still triggers real full-screen, so you don't lose anything.

## What it does

- **Click** the green button → window fills the visible screen area (respects the menu bar and Dock)
- **Click again** → window returns to its previous size and position
- **Option-click** → passes through to macOS, entering true full-screen as normal
- Works across multiple displays
- No Dock icon — lives entirely in the menu bar

## Requirements

- macOS 13 Ventura or later
- Apple Silicon (arm64)
- Xcode Command Line Tools (`xcode-select --install`)

## Build & install

```bash
bash build.sh
open build/GreenButton.app
```

The first time you open the app it will explain what it needs and offer to open System Settings directly.

**Grant Accessibility permission:**  
System Settings → Privacy & Security → Accessibility → enable GreenButton

Then relaunch the app. The permission survives rebuilds because `build.sh` creates a stable self-signed certificate ("GreenButton Local Dev") in your login keychain and reuses it every time.

## Menu

| Item | Description |
|---|---|
| Enabled | Toggle the intercept on/off without quitting |
| Launch at Login | Register/unregister with `SMAppService` |
| Quit | Exit the app |

## How it works

1. A `CGEventTap` intercepts every `leftMouseDown` and `leftMouseUp` at the session level.
2. On mouse-down, the Accessibility API (`AXUIElementCopyElementAtPosition`) checks whether the element under the cursor has the subrole `AXFullScreenButton` or `AXZoomButton`.
3. If so, both events are swallowed. If the window is already in full-screen, or the user is holding Option, the events pass through unchanged.
4. On the swallowed mouse-up, the window's `AXPosition` and `AXSize` are set to the `visibleFrame` of the screen it's on (with correct y-axis flipping between CGEvent and NSScreen coordinate systems). The original frame is saved.
5. A second click detects the saved snapshot and restores the original frame.
6. A 2-second timer re-enables the event tap if macOS ever disables it.

## Project layout

```
GreenButton/
  AppDelegate.swift   – all app logic
  main.swift          – NSApplication entry point
  Info.plist          – bundle metadata
build.sh              – compile, bundle, sign
build/
  GreenButton.app     – output (gitignored)
```
