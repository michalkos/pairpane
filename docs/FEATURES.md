# Pairpane — Features

What the app can do today, grouped by area. User-facing: what you can do and how, not how it's built (see `docs/ARCHITECTURE.md` for that). Keep it current: every commit that adds, changes or removes user-visible behavior updates this file.

## Window & layout
- One main window for the app's lifetime. The red close button, or ⌘W with one tab, hides it. Dock click, ⌘Tab or Spotlight bring it back.
- Workspace tabs: press ⌘T or choose File ▸ New Tab to start from the current folders and split layout with fresh history. The tab bar appears when two or more tabs are open, with + to add another. Click a tab or use ⌃Tab / ⌃⇧Tab to switch; drag a tab sideways to reorder. Dual-pane tabs show both folder names and shorten them only as needed. The strip scrolls when tabs run out of room. Close a tab with its hover × or a middle-click. ⌘W closes the selected tab when several are open. File ▸ Reopen Closed Tab (⇧⌘T) brings back the last closed tab (folders, history and layout) where it was; the last 20 closed tabs are remembered until quit. Right-click a tab for Duplicate Tab, Close Tab, Close Other Tabs and Reopen Closed Tab.
- Open in New Tab: File ▸ Open in New Tab (⌃⌘O) or the context menu for the selected folder, ⌘-double-click a folder (list or icons), or ⌘-click a sidebar entry (also in its context menu; tags open their tag view). The new tab opens next to the current one and is selected.
- Summoning across Spaces: the window comes to your current Space (default) or macOS switches to the window's Space (Settings ▸ General).
- Translucent, collapsible sidebar (⌃⌘S or toolbar button).
- Dual pane: toggle a second pane (⌥⌘2, View ▸ Dual Pane, toolbar). The toolbar shows a split rectangle when you can open the second pane and a single rectangle when you can close it. Collapsing the second pane keeps its folder and history; the divider position is remembered.
- Active pane follows focus: click into a pane or press Tab to switch. The active pane has an accent bar on its header (dual layout).
- Customizable toolbar (View ▸ Customize Toolbar…): Back, Forward, View (List | Icons), New Folder, Copy Path, Copy/Move to other pane, Trash, Hidden Files, Refresh, Sort By, Dual Pane, Search; extras: Enclosing Folder, Quick Look, Open in Terminal, Open in Editor.

## Browsing
- File list columns: Name, Date Modified, Size and Kind by default; also Date Created, Date Added, Date Last Opened, Version, Tags and Comments. Dates from today and yesterday read "Today at …" / "Yesterday at …". Right-click the column header (or Settings ▸ Columns) to show/hide them; drag headers to reorder and edges to resize. One setting for both panes, remembered across launches. Color tags show as dots at the end of the Name column (as in Finder).
- List or icon view per pane: View ▸ as List (⌘1) / as Icons (⌘2) or the toolbar's View control; each pane (and tab) keeps its own. Icon view: a grid of 64pt icons with names (up to two lines; a longer rest is middle-truncated on the second); files show Quick Look thumbnails as they scroll into view. It works like the list: same selection, arrows, type-to-select, Space, ⌘↓ / double-click, Return to rename, context menu, drag and drop, hidden items dimmed, sorted by the pane's sort (Sort By). Click an icon or its name to select it, double-click without modifiers to open it, or start a selection rectangle from the space around the items. Folders don't expand there; switching to icons collapses expanded folders.
- Calculate All Sizes (View menu or Settings ▸ Columns, all panes): folder and package sizes fill the Size column one by one, measured in the background without holding up browsing. A folder whose own entries change is measured again; Refresh (⌘R) measures every folder again. Sorting by Size still orders folders by name.
- Click a header to sort (folders always first) by Name, any date, Size or Kind; Sort By also in the toolbar (lists the shown columns). Hiding the sort column sorts by Name.
- Breadcrumb header: click any segment to jump to that folder (inside the home folder the path starts at it, e.g. me › Downloads; ⌘↑ still goes above it); hovering a truncated segment expands its full name. Summary line: item count ("N of X items selected (14.2 MB)" with more than one selected: the selected files' combined size, folders not counted) and free space on the volume.
- Navigation: double-click or ⌘↓ opens (⌘-double-click: in a new tab); ⌘↑ enclosing folder; ⌘[ / ⌘] back/forward; Go ▸ Go to Folder… (⇧⌘G, accepts `~`); Go ▸ Trash.
- Go ▸ Connect to Server… (⌘K): enter a server address (`smb://server/share`; without a protocol SMB is used; also `nfs://`, `afp://`, WebDAV `https://`…) or pick a recent one from the field's list (last 10, typed passwords never kept). The share is mounted (macOS asks for credentials or which shares to mount when needed) and opens in the active pane. A share that's already mounted just opens.
- Opening a symbolic link to a folder navigates to its destination in the pane. Links to files open in their default app, and links to apps launch the app.
- File ▸ Open With opens selected files or packages in an app you choose. The submenu shows names and icons for apps that can open every selected item, marks a shared default, and offers Other… to pick an app for this use.
- Going up selects the folder you came from; Back/Forward restore the selection you left.
- Type-to-select by name prefix, ↑/↓, ⌘A select all.
- Expandable folders (list outline): click a folder's triangle, or press →, to show its contents indented below it, at any depth; ← collapses (or, on a row inside, selects its folder); ⌥-click or ⌥→ expands every level below. Selection can span levels and every action works on nested items. Expanded folders update live; everything collapses when you navigate away (coming back, a nested selection selects its top-level folder). Not in search or tag views.
- Live updates: the list (and any expanded folder) reloads when the folder changes on disk, keeping selection. On network volumes, where macOS doesn't report other computers' changes, it also reloads whenever the window becomes active. If the folder is deleted or its volume ejected, the pane moves to the nearest existing parent.
- Quick Look: Space or ⌘Y; arrow keys move through the list (or icons) while the panel is open.
- Show hidden files per pane (⇧⌘., View menu, toolbar); hidden items are drawn dimmed.
- Toolbar Search field with two scopes, picked from its magnifier menu (Filter / Search Subfolders) or by shortcut; the field shows the active pane's filter or query. Tag views only filter.
- Filter (⌘F): instant, case- and diacritic-insensitive name filter of the active pane (top-level names only), kept per pane; Esc clears. Text starting with `/` is a case-insensitive regex (closing `/` optional; invalid patterns turn red).
- Search Subfolders (⌥⌘F): name search through the active folder and its subfolders, shallowest matches first, results stream in, shown with a path column; capped at 10,000 results. ✕/Esc returns to the folder.
- Switching scope keeps the typed text: filtering leaves search results for their folder, searching drops the filter.

## Dual-pane actions
- Copy / Move selection to the other pane (F5 / F6, toolbar).
- Match Other Pane to This Folder (⇧⌘M).
- Swap Panes (Go menu, ⌘U): the two panes trade folders, back/forward history, selection, sort, hidden-files setting and view. Focus stays on the same side.
- Open a folder in the other pane (context menu, ⌥-click or middle-click in the sidebar).

## File operations
- Copy (⌘C), Paste (⌘V), Move Items Here (⌥⌘V), Paste as Symlink (⌃⌘V; creates symbolic links to the copied items, with absolute paths); Copy as Pathname (⌥⌘C; current folder when nothing is selected).
- New Folder (⇧⌘N) and New File (⌥⌘N, empty `untitled.txt`), both followed by inline rename.
- Inline rename with Return (name stem pre-selected; Esc cancels).
- Move to Trash (⌘⌫) with a confirmation sheet (Return to confirm, Esc to cancel). Delete Immediately… (⌥⌘⌫, hold ⌥ in the menu) asks for its own confirmation. Afterwards the row below the removed items is selected (or the one above, at the end of the list).
- Trash (Go ▸ Trash, or Favorites when turned on in Settings ▸ Sidebar) shows your Trash folder. macOS lets only apps with Full Disk Access read it: without access the pane says so and offers Open Privacy Settings…. In the Trash, Move to Trash becomes Put Back (⌘⌫, File menu, context menu, toolbar): the selected items return to where they were trashed from (undoable); items whose original location is unknown stay, with an alert. New Folder/File, Paste, Compress and Copy/Move to Other Pane into it are disabled there.
- File ▸ Eject “Name” (⌘E) ejects the drive or share holding the selected item, or else the active pane's folder; the pane then moves off the gone volume.
- Empty Trash… (app menu, ⇧⌘⌫) asks for confirmation (with the item count), then permanently deletes everything in the Trash, including items trashed from other volumes (the Trash view lists only the startup disk's). Without Full Disk Access it explains how to grant it.
- Compress (File menu, context menu): a zip next to the items, named like Finder's (`Name.zip`, `Archive.zip` for several, `… 2.zip` if taken). Hold ⌥ for Compress with Password…: asks for a single-line password twice (up to 80 bytes) and makes an encrypted zip, with AES-256 (default; opens in Pairpane and apps such as 7-Zip or Keka) or ZipCrypto (weak, but opens almost anywhere). Encrypted zips don't keep Finder tags, comments and other extended attributes. Disabled in tag/search views.
- Extract (File menu, context menu of archives): unpacks each selected `.zip`, `.tar`, `.tar.gz`/`.tgz`, `.tar.bz2`/`.tbz`/`.tbz2`, `.tar.xz`/`.txz` or `.aar` next to it and selects the result: the item itself if the archive holds just one, else a folder named after the archive (`… 2` if taken). Password-protected zips (ZipCrypto, AES) ask for their password, again if it's wrong. Undoable. Disabled in tag/search views and the Trash. Opening an archive (double-click, ⌘↓) extracts it the same way if its default app is Archive Utility; turn this off in Settings ▸ General. Archives with another default app, or in tag/search views and the Trash, open in their default app.
- Undo / Redo (⌘Z / ⇧⌘Z) for copy, move, paste as symlink, rename, trash, new folder/file, compress, extract. If one is stopped or fails partway, the items it finished can be undone. Delete Immediately can't be undone.
- Conflict sheet: Keep Both, Replace, Skip, Stop, with "Apply to All" for multi-item operations.
- Progress sheet with Cancel for operations longer than ~0.5s; results are selected afterwards.
- Copies within one APFS volume are copy-on-write clones: near-instant and take no extra space until edited. Copies to another volume show byte progress.
- Refresh (⌘R).
- Get Info (⌘I): an info window per selected item (or for the current folder): kind, path, size (Calculate for folders), dates, Hide Extension, Hidden; editable permissions (R/W/X grid or octal), owner, group, Locked; More Info (Spotlight: content created, last opened, dimensions, duration, version, where from; long values collapsed behind Show More); tags (add/remove; typing suggests the color tags and tags in use); comments.
- Share… (context menu): the system share popover.
- Open in Terminal / Open in Editor (File menu, toolbar) for the selected folder or the current one; apps chosen in Settings (editor is asked for on first use).

## Context menu (list and icons)
- On items: Open, Open With ▸ (file and package selections), Open in Other Pane and Open in New Tab (folder selections), Show in Enclosing Folder (tag and search views: opens the item's folder in the pane with it selected), Quick Look, Get Info, Rename, Extract (archives), Compress / Compress with Password… (⌥), Copy, Copy as Pathname (⌥), Share…, Copy/Move to Other Pane, Tags ▸ (the color tags, checked when the selection has them; choosing one adds it, or removes it if every item has it; undoable), Add to Group ▸, Move to Trash (Put Back in the Trash) / Delete Immediately (⌥).
- On empty space: New Folder, New File, Get Info, Paste, Move Items Here (⌥), Paste as Symlink, Refresh.

## Drag and drop
- Drag between panes, onto folder rows or icons (an expanded folder also takes drops over its children), and onto sidebar rows. Same volume = move, other volume or ⌥ = copy, ⌘ = move. Dropping onto the Trash (its sidebar row or a pane showing it) moves the items to the Trash.
- Drop onto a breadcrumb segment to move or copy items into that folder, e.g. up the hierarchy (same move/copy rules; the segment highlights).
- Spring-loaded folders: hover a folder (list, icons or sidebar) during a drag to open it. Hovering a workspace tab switches to it.
- Drag files out to other apps; accept drops from other apps, including file promises (Mail, Photos…).

## Sidebar
- Sections: Devices, Recent Folders, Tags, Favorites, then your own groups. Sections collapse; collapse state is remembered.
- Click opens in the active pane; ⌥-click or middle-click opens in the other pane (expanding dual layout); ⌘-click opens a new tab. The entry matching the active pane's folder is highlighted.
- Devices: mounted volumes with live free space and an eject button for every non-internal one: external and removable drives, disk images, and network shares (which it unmounts). Right-click ▸ Eject does the same; a failed eject (e.g. a file still open on the drive) shows why.
- Recent Folders: the last 15 folders shown in either pane, except the Trash (collapsed by default).
- Tags: Finder color tags plus custom tags in use; clicking one shows all tagged files as a live, read-only virtual folder.
- Favorites: Home, Desktop, Documents, Developer, Downloads, Applications, iCloud Drive (when present), and Trash when turned on in Settings ▸ Sidebar.
- Custom groups: create/rename/delete groups; pin folders by dragging them between a group's rows or onto its header; reorder by drag, also across groups. Per group (header context menu): Sort by Name (A–Z by displayed title; drops just add to the group) or Custom Order (drag order, kept while sorted by name). Per-pin: Open in Opposite Pane, Open in New Tab, Reveal Parent Folder, Change Icon… (SF Symbol picker), Rename Alias…, Move to Group ▸, Remove from Sidebar. Missing folders are dimmed, never removed.

## Session memory
- Restored on relaunch: tab order and the selected tab. Each tab restores its layout, split ratio, active pane, and both panes' location (including tag/search views), history, sort, hidden-files setting, view (list or icons), and selection. Window geometry, sidebar visibility and width, custom groups, collapsed sections, recent folders and Connect to Server's recent servers are shared by all tabs.
- Missing folders on restore fall back to the nearest existing parent (or Home), with a short banner in the pane.

## Settings (⌘,)
- General: summon mode, default for showing hidden files, Extract archives when opening them (on by default), Terminal and editor apps, Install Command-Line Tool….
- Sidebar: show/hide and reorder the built-in sections; Show Trash in Favorites (off by default).
- Columns: which file list columns show (both panes); Calculate all sizes.
- Default Viewer: set Pairpane as the default file viewer for other apps' "Show in Finder" reveals, and restore Finder; also shows (read-only) which app opens folders. Limits in `README.md`.

## Integration
- App menu ▸ About Pairpane: standard About panel with version, build and copyright.
- Automatic updates (Sparkle): App menu ▸ Check for Updates…, plus daily background checks (on by default via `SUEnableAutomaticChecks`; Sparkle's standard update window). Updates come from the latest non-prerelease GitHub Release. Disabled in builds without a real EdDSA public key (development builds until it is set, unit tests).
- Folders sent from other apps or `open -a Pairpane <path>` open in the active pane of a new workspace tab. File and package reveals open the parent and select the requested items in the current tab.
- `pairpane` command-line tool: `pairpane` opens the current folder in a new tab, and `pairpane <path…>` opens a folder or reveals files; a missing path prints an error and exits 1 without opening anything. Install it with app menu ▸ Install Command-Line Tool… or Settings ▸ General (symlink in `/usr/local/bin` if writable, else `~/.local/bin`; never replaces a file that isn't Pairpane's).
