# Pairpane

A fast, native, dual-pane file manager for macOS, built as a daily replacement for Finder.

Pairpane keeps the parts of Finder that feel like the Mac (Quick Look, tags, native icons, drag and drop with any app) and fixes the parts that get in the way:

- **One window, always.** No duplicate windows across Spaces. A Dock click, ⌘Tab, Spotlight, or "Show in Finder" from another app reuses the same window, either pulling it to your current Space or switching to its Space.
- **Single or dual pane, in one window.** Toggle a second pane with ⌥⌘2. Collapsing it keeps its folder and history. Copy or move to the other pane with F5 / F6.
- **It remembers everything.** Quit and relaunch to get back your tabs, layouts, folders, history, sort, view mode, selection, and sidebar. Folders that went missing fall back to their nearest existing parent.
- **A sidebar you can organize.** Devices with live free space and eject buttons, Recent Folders, Finder tags as live virtual folders, Favorites, and your own groups of pinned folders with custom names and SF Symbol icons.

## Screenshots

![Pairpane in dual-pane list view, with tags and a custom sidebar group](docs/images/dual-pane.png)

## Features at a glance

| Area | What you get |
|---|---|
| Browsing | List view with expandable folders and configurable columns, or an icon grid with thumbnails, set per pane. Breadcrumb path bar, type-to-select, Quick Look, folder sizes on demand, and live updates when files change on disk. |
| Workspace | Tabs (⌘T), each with its own single or dual layout. The active pane follows keyboard focus (Tab switches). Customizable toolbar. |
| Finding things | Inline name filter (⌘F, `/regex/` supported) and recursive search (⌥⌘F) that streams results with a path column. |
| File operations | Copy, move, paste (also as symlinks), rename, new folder or file, trash, delete, compress (optionally with a password), and extract archives. Same-volume APFS copies are instant clones. Conflict and progress sheets. Undo and redo for all of these except Delete Immediately. |
| Trash and volumes | Browse the Trash, Put Back, and Empty Trash. Connect to Server (⌘K) for SMB, NFS, AFP and WebDAV shares. Eject drives and shares (⌘E). |
| Info | Get Info windows with editable permissions, owner, tags, and comments, plus Spotlight metadata. |
| Integration | Can be set as the default file viewer, so "Show in Finder" in other apps goes to Pairpane. Includes Open With, Open in Terminal or Editor, Share, and the `pairpane` command-line tool. |

The full, current list, with every shortcut and menu entry, is in [`docs/FEATURES.md`](docs/FEATURES.md).

## Install

Pairpane runs on macOS 26 or later.

- **Download (recommended).** Get the Developer ID signed, notarized dmg or zip from the latest [GitHub Release](https://github.com/michalkos/pairpane/releases/latest) and drag Pairpane to `/Applications`. Release builds update themselves through Sparkle (App menu ▸ Check for Updates…, plus daily background checks).
- **From source.** Follow [Build and run](#build-and-run) below, then copy `build/Build/Products/Debug/Pairpane.app` to `/Applications` if you like.

There is no Homebrew Cask yet.

## Requirements (to build)

- macOS 26 or later
- Xcode 26 or later (CI pins Xcode 27.2)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and run

```sh
xcodegen generate   # creates Pairpane.xcodeproj from project.yml (gitignored, never edit it)
xcodebuild -scheme Pairpane -destination 'platform=macOS' -derivedDataPath build build
xcodebuild -scheme Pairpane -destination 'platform=macOS' -derivedDataPath build test
open build/Build/Products/Debug/Pairpane.app
```

Run `xcodegen generate` again after you add or remove source files or edit `project.yml`. You can also run `open Pairpane.xcodeproj` and work in Xcode.

Local builds are ad-hoc signed. Pairpane isn't sandboxed (release builds included), so it can see everything your user account can. For protected locations, and to browse the Trash, grant Full Disk Access in System Settings ▸ Privacy & Security.

## Command-line tool

Install `pairpane` from the app menu (**Install Command-Line Tool…**) or from Settings ▸ General. It is a symlink in `/usr/local/bin` if that is writable, otherwise in `~/.local/bin`.

```sh
pairpane             # open the current folder in a new tab
pairpane ~/Developer # open a folder
pairpane notes.md    # reveal a file (opens its folder and selects it)
```

You can also use `open -a Pairpane <path>`.

## Making Pairpane the default file viewer

Settings ▸ Default Viewer ▸ **Set Pairpane as Default** sets `NSFileViewer` in the global defaults (`defaults write -g NSFileViewer app.pairpane.Pairpane`), which sends "Show in Finder" and reveal requests from apps that use `NSWorkspace` to Pairpane. **Restore Finder** removes it. Each app reads this setting itself, so apps that are already running may keep using Finder until you quit and reopen them (or log out and back in). Apps that script Finder directly (AppleScript `tell application "Finder"`) still use Finder.

Some things can't be changed:

- Which app opens folders (`open ~/Downloads`, folders opened from other apps, Dock stacks). macOS treats folders (`public.folder`) as a protected type and rejects requests from apps to change their default handler, so these keep opening in Finder. The Settings pane only shows the current handler.
- Finder's own windows, the Desktop, and Open/Save dialogs always belong to Finder.

Restore Finder before you delete Pairpane. To undo it by hand, run `defaults delete -g NSFileViewer`.

## How it's built

Swift 6 with strict concurrency. The only third-party dependency is Sparkle, for auto-updates. AppKit handles the window, split views, file lists, and sidebar for speed and drag-and-drop fidelity. SwiftUI, hosted in AppKit, handles settings, breadcrumbs, popovers, and status lines.

```
Sources/
  App/         entry point, AppDelegate, menus, toolbar, window summoning, `pairpane`
  Workspace/   tabs, panes, file list and icon views, file operation UI
  Sidebar/     devices, recents, tags, favorites, custom groups
  FileEngine/  directory loading, operation queue, FSEvents watching, Spotlight, Trash, server mounts
  Session/     versioned session snapshot, save and restore
  Settings/    settings window and preferences
  Shared/      small helpers used by several modules
Tests/         Swift Testing suites mirroring Sources/
```

How the pieces fit together (state, action routing, threading) is described in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the build and test workflow, code conventions, and what a change needs before it lands.

## Project docs

| File | Purpose |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Modules, data flow, and threading as the code stands |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | How to build, test, and submit changes |
| [`docs/RELEASING.md`](docs/RELEASING.md) | Release pipeline: signing, notarization, required secrets |
| [`docs/FEATURES.md`](docs/FEATURES.md) | What the app does today, kept current with every change |
| [`AGENTS.md`](AGENTS.md) | Conventions and invariants for contributors and coding agents |

## License

Copyright (C) 2026 Michal Kos

Pairpane is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [`LICENSE`](LICENSE) for the full text (GPL-3.0-or-later).
