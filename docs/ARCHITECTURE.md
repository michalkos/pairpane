# Pairpane architecture

How the code is put together today. For behavior see [`FEATURES.md`](FEATURES.md); for the hard
rules agents follow see [`CLAUDE.md`](../CLAUDE.md).

## Modules

One app target, no frameworks. Folders under `Sources/` are modules by convention only.

| Folder | Owns | Key types |
|---|---|---|
| `App/` | Entry point, app delegate, main menu, toolbar, the one window, Spaces summoning, `pairpane` CLI | `main.swift`, `AppDelegate`, `MainWindowController`, `MainMenu`, `MainToolbar` / `ToolbarButton`, `WindowSummoner`, `OpenRequest`, `OpenWithMenu`, `CommandLineTool`, `AppUpdater` (Sparkle) |
| `Workspace/` | Tabs, panes, file views, file operation UI, Get Info | `WorkspaceTabs`, `WorkspaceState`, `PaneState`, `PaneLocation`, `FileBrowser`, `FileListViewController`, `FileIconViewController`, `PaneViewController`, `WorkspaceSplitViewController`, `FileContextMenu`, `FileOperationsController`, `ListUpdate`, `FileSortDescriptor`, `ThumbnailCache` |
| `Sidebar/` | Sidebar model and outline view | `SidebarStore`, `SidebarViewController`, `CustomGroups`, `RecentFolders`, `FinderTag` |
| `FileEngine/` | Filesystem I/O, no UI | `DirectoryLoader`, `DirectoryWatcher`, `SpotlightQuery`, `FileOperationQueue` / `FileOperationRunner`, `FileItem`, `FileInfo`, `Archive`, `Trash` (Trash folders, Put Back records, Empty Trash's list), `DSStore` (`.DS_Store` reader), `ServerConnection` (Connect to Server: NetFS mounts, recent servers) |
| `Session/` | Save and restore the session | `SessionSnapshot`, `SessionStore`, `SessionRestore` |
| `Settings/` | Preferences and the Settings window | `AppSettings`, `SettingsWindowController`, `DefaultFileViewer`, `ExternalApp` |
| `Shared/` | Small helpers used by several modules | `FileDrop`, `SpringLoader`, `ActionMenuItem`, `releaseInBackground` |

`Tests/` mirrors this layout (Swift Testing). `Tests/Perf/PerfHarnessTests.swift` is an opt-in timing
harness, run through `scripts/perf-harness.sh`.

## The window

`main.swift` is a manual entry point (no `@main`, no SwiftUI `App`) so the app controls window creation.
There is exactly one main window for the app's lifetime: `MainWindowController.shared` (private init).
Closing it only hides it; every entry point (launch, Dock click, external open requests via
`AppDelegate` and `OpenRequest`) shows it through `WindowSummoner.summon()`, which applies the Spaces
mode (`SummonMode`). AppKit window restoration is off; `SessionStore` does it instead. As a unit-test
host the app creates no window.

```
NSWindow (MainWindowController: window delegate, toolbar delegate, menu action target)
└─ NSSplitViewController
   ├─ SidebarViewController ──────────────── SidebarStore
   └─ WorkspaceTabsViewController ────────── WorkspaceTabs
      └─ WorkspaceSplitViewController ────── WorkspaceState  (one per tab, kept; the selected one shows)
         ├─ PaneViewController (left)  ───── PaneState
         │  └─ FileListViewController | FileIconViewController   (FileBrowser, by pane.viewMode)
         └─ PaneViewController (right) ───── PaneState  (hidden, never reset, in single layout)
```

## State and data flow

All models are `@Observable @MainActor` classes. Views read them and write back user intent; nothing
else holds pane state.

- **`WorkspaceTabs`** holds the ordered tabs, each a `WorkspaceState`. Only the selected tab's
  workspace is browsing (watching and loading live); the others are idle until selected. Closed
  tabs are kept as `WorkspaceSnapshot`s in memory (not in the session) for Reopen Closed Tab.
- **`WorkspaceState`** is the single source of pane state: `left` and `right` `PaneState`, `layout`
  (single/dual), `activeSide`, `splitRatio`. Both panes live as long as the workspace; collapsing the
  right pane only hides it. The active pane follows keyboard focus.
- **`PaneState`** holds one pane: its `location`, back/forward history (with per-entry selection), the
  loaded `items`, `expanded` folder children (list outline), `selection`, `sort`, `showHidden`,
  `viewMode`, the inline `filter`, `extras` (costly fields the shown columns need), and with Calculate All
  Sizes on, `folderSizes` (measured one folder at a time after each listing lands, keyed by `FileItem`). It owns the
  loader task, the `DirectoryWatcher`, and for tag locations the `SpotlightQuery`.
- **`PaneLocation`** is what a pane shows: `.folder`, or a read-only virtual folder (a tag, as a live
  Spotlight query, or a recursive search under a root). `PaneState.currentURL` is nil in virtual
  folders, and anything that creates items in "this folder" (paste, new folder, drops, copy/move to
  the other pane) guards on it.
- **`FileBrowser`** is the protocol both views implement (`FileListViewController`: view-based
  `NSOutlineView` with configurable columns; `FileIconViewController`: `NSCollectionView` grid with
  `ThumbnailCache` thumbnails). `PaneViewController` swaps them when `pane.viewMode` changes.
  Selection, rename, drops, context menu and Quick Look are shared through protocol extensions, so
  per-item behavior works in both.

### Action routing

```
Main menu ─┐
Toolbar ───┼─▶ @objc action on MainWindowController ─▶ workspace.activeBrowser / activePane
Context ───┘   (untargeted items reach it via the responder chain)
menu

                 validateMenuItem / validateToolbarItem ─▶ canPerform(_:)  (one shared rule set)
```

- File, Go and pane actions live in `MainWindowController`, which as the window delegate is always in
  the responder chain, so they act on the active pane whatever has focus. They reach the active pane's
  view through `WorkspaceSplitViewController.activeBrowser`.
- Toolbar buttons are `ToolbarButton` cases (raw value = autosaved identifier, never renamed) that send
  the same selectors. `FileContextMenu` builds the right-click menu as untargeted items with the same
  selectors. Main menu, context menu and toolbar all validate through `canPerform`.
- **Sidebar:** `SidebarViewController` reports clicks to one closure built in `MainWindowController`
  with an `OpenTarget` (`.activePane`, `.inactivePane` for ⌥/middle-click, `.revealInActivePane`),
  which routes to the selected tab's `WorkspaceState`. New sidebar routing goes there.
- Custom sidebar groups are a `CustomGroups` value owned by `SidebarStore` and changed only through
  `SidebarStore.updateGroups`.

### File operations and undo

```
FileBrowser / sidebar ─perform(FileOperation)─▶ FileOperationsController (main actor, per window)
                                                 │  conflict + progress sheets, selects results
                                                 ▼
                                    FileOperationQueue (actor: orders jobs, one at a time)
                                                 ▼
                                    FileOperationRunner.run (@concurrent: blocking FS work)
```

- `FileOperation` is a `Sendable` enum (copy, move, rename, trash, delete, new folder/file, restore,
  compress, extract). Views and the sidebar never touch the filesystem; they get a `perform(FileOperation)`
  closure.
- The Trash is a plain `.folder(Trash.home)` location; `PaneState.isTrash` turns Move to Trash into Put Back
  (a `restore` to the locations `Trash.originalLocations` reads from Finder's Put Back records in the Trash's
  `.DS_Store`, which `FileManager.trashItem` writes too) and disables creating items there. Empty Trash is a
  `delete` of `Trash.contents` (every volume's Trash). `~/.Trash` is TCC-protected: without Full Disk Access
  these fail with a permission error, which the pane header and the Empty Trash alert explain.
- `FileOperationsController` registers each operation's inverse (`FileOperation.undo(after:)`) with
  its `UndoManager`, which is the window's (`windowWillReturnUndoManager`), and the redo once undone.
  New operations must define their undo there. Delete Immediately has none.
- Whether a drop moves or copies is decided in one place, `FileDrop.transfer`.

### Session snapshot and restore

- `SessionSnapshot` (versioned, `currentVersion`) holds the tabs (`WorkspaceTabsSnapshot` →
  `WorkspaceSnapshot` → `PaneSnapshot`; the selected workspace is also kept in `workspace` for files
  written before tabs), the window (frame, sidebar visibility and width), `SidebarStore.snapshot`
  (groups, collapsed sections) and Connect to Server's `recentServers` (optional: older files lack it). A file with another version is moved to `session.json.bak` and the
  app starts fresh; there are no migrations.
- `MainWindowController.init` loads it via `SessionStore.load()`, passes it through
  `SessionRestore.validated` (missing folders fall back to the nearest existing ancestor or Home and
  produce `PathFallback` banners), and builds the window from it before showing it.
- Saving: `startSavingSession` observes `(tabs.snapshot, sidebarStore.snapshot)` with `Observations`
  and calls `SessionStore.scheduleSave` (debounced, 1s, latest wins). Window moves/resizes and sidebar
  resizes call `scheduleSessionSave` directly. `flush()` writes synchronously on quit. New persisted
  state must be part of `sessionSnapshot` and observable, or trigger `scheduleSessionSave`.
- Tests inject a temp directory into `SessionStore`, never the real Application Support.

### Settings

Preferences are settings, not session state. `AppSettings.shared` is backed by UserDefaults and
written on every change. `MainWindowController.startApplyingSettings` observes the keys the window
needs (hidden/ordered sidebar sections, show hidden files, file list columns) and pushes them into
`SidebarStore` and every tab's panes. Readers that act on demand read their key each time instead
(`SummonMode.current()`, `ExternalApp.appURL`).

## Threading

Swift 6 strict concurrency (`SWIFT_STRICT_CONCURRENCY: complete`). Everything UI-facing is
`@MainActor`; filesystem work runs off it and results hop back.

- **Loading.** `DirectoryLoader` is a `Sendable` struct whose `load` / `items(at:)` are `@concurrent`.
  Listings of 2,000+ entries are read in parallel chunks (up to 8); file kinds are looked up once per extension (`KindCache`). Recursive
  search walks the tree in a detached task and streams batches. `PaneState` runs each load in a
  `loadTask`; every navigation cancels the previous one, and results from a superseded load are dropped.
  `items` keeps showing the old location until the new listing lands.
- **Sorting and diffing off main.** A loaded listing is sorted and, for a reload of the shown folder,
  compared with the items it replaces inside `PaneState.Listing.make` (`@concurrent`). The comparison
  is a `ListUpdate` (removed / inserted / changed row indexes, matched by name), exposed as
  `PaneState.lastUpdate`. `FileListViewController` patches just those rows when the list is flat and
  the order held; otherwise it reloads. The icon grid always reloads. Sorting uses
  `FileSortDescriptor` (`sortedInBackground` for tag results and expanded folders; `merging` for
  streaming search batches; names via `NaturalOrder`). Changing a pane's sort re-sorts the loaded
  items and expanded folders off main (`sortTask`), dropping superseded sort tasks on further sort
  changes or navigation; in-flight loads re-sort off main if the pane's sort changed before they land.
- **Watching.** `DirectoryWatcher` wraps one recursive FSEvents stream per pane (latency 0.15s,
  delivered on the main queue) covering the folder and its expanded subfolders, and reports the set of
  folders whose direct contents changed. Unmounts, root changes and must-scan events report every
  watched folder; a pane whose folder vanished walks up to the nearest existing ancestor. FSEvents misses
  other computers' changes on network volumes, so `MainWindowController` also has the shown panes reload
  their folder when the window becomes key (`PaneState.reloadIfOnNetworkVolume`).
- **Live-reload coalescing.** While a listing of the folder is in flight, further change events only
  mark it pending (`pendingLiveReloads`); when the listing lands, one more reload runs. Expanded
  folders do the same per folder (`childLoads`). A burst of events therefore costs at most one extra
  listing, not one per event.
- **Freeing off main.** Dropping a 50k-item listing takes 50–100ms, so old and unchanged listings are
  handed to `releaseInBackground` (`Shared/ReleaseInBackground.swift`), which lets the last reference
  go in a detached utility task.
- **File operations.** `FileOperationQueue` is an actor that only orders jobs; `FileOperationRunner.run`
  is `@concurrent` and does the blocking work, reporting progress through an `AsyncStream`. Conflict
  questions are asked off the main actor and answered by the controller's sheet.
- **Other off-main work.** Sidebar volume info and missing-folder checks (`SidebarStore`, `@concurrent`
  statics), Get Info reads (`FileInfo`), Quick Look thumbnails (`ThumbnailCache`, generated for visible
  items only). `SpotlightQuery` runs on the main run loop; Spotlight gathers in the background.
- **Session writes** stay on the main actor: the file is tiny.

Check changes in these paths with `scripts/perf-harness.sh` (targets are listed in
[`CONTRIBUTING.md`](../CONTRIBUTING.md)).
