import Foundation

/// What the file list's right-click menu shows (Finder-style), decided from the selection as it is
/// once the right-click has adjusted it (`selection(afterClickOn:in:)`): item actions for a
/// selection, folder actions (Get Info: of the folder) for empty space. `FileBrowser.contextMenuItems`
/// (list and icon view) turns the entries into menu items that send `MainWindowController` actions through the responder
/// chain, so they act on the active pane and share the main menu's validation.
enum FileContextMenu {
    enum Entry: Equatable {
        case open, openWith, openInOtherPane, openInNewTab, showInEnclosingFolder, quickLook, rename, copy, copyPath, share, copyToOtherPane, moveToOtherPane
        case getInfo, extract, compress, compressWithPassword, tags, addToGroup, moveToTrash, deleteImmediately
        case newFolder, newFile, paste, pasteByMoving, pasteAsSymlink, refresh
        case separator
    }

    /// Entries for `selection` (empty: the click was on empty space). Open in Other Pane, Open in New Tab
    /// and Add to Group need a folder in the selection. Open With is for files and packages. Copy/Move to Other Pane
    /// need the dual layout. Share… is for items only, as in Finder. Show in Enclosing Folder is for
    /// virtual folders (tag, search), whose items live elsewhere. Extract is for archives only. Tags ▸ toggles color tags.
    /// `copyPath`, `compressWithPassword`, `pasteByMoving` and `deleteImmediately` are ⌥ alternates of the entry before them.
    static func entries(for selection: [FileItem], isDual: Bool, isVirtual: Bool = false) -> [Entry] {
        guard !selection.isEmpty else {
            return [.newFolder, .newFile, .separator, .getInfo, .separator, .paste, .pasteByMoving, .pasteAsSymlink, .separator, .refresh]
        }
        let hasFolder = selection.contains(where: \.isFolder)
        var entries: [Entry] = hasFolder ? [.open, .openInOtherPane, .openInNewTab] : [.open, .openWith]
        if isVirtual { entries.append(.showInEnclosingFolder) }
        entries += [.quickLook, .separator, .getInfo, .rename]
        if canExtract(selection) { entries.append(.extract) }
        entries += [.compress, .compressWithPassword, .separator, .copy, .copyPath, .share]
        if isDual { entries += [.copyToOtherPane, .moveToOtherPane] }
        entries += [.separator, .tags]
        if hasFolder { entries.append(.addToGroup) }
        return entries + [.separator, .moveToTrash, .deleteImmediately]
    }

    /// Whether `selection` is all archives that Extract opens.
    static func canExtract(_ selection: [FileItem]) -> Bool {
        !selection.isEmpty && selection.allSatisfy { !$0.isDirectory && Archive.stem(of: $0.name) != nil }
    }

    /// The rows selected when a right-click on `row` (-1: empty space) opens the menu: a click inside
    /// the selection keeps it, on another row selects just that row, on empty space clears it.
    static func selection(afterClickOn row: Int, in selected: IndexSet) -> IndexSet {
        guard row >= 0 else { return [] }
        return selected.contains(row) ? selected : [row]
    }
}
