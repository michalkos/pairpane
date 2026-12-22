import AppKit
import Quartz

/// A pane's file view: the list (`FileListViewController`) or the icon grid (`FileIconViewController`).
/// `PaneViewController` shows the one `pane.viewMode` picks; menu actions reach the active pane's
/// through `WorkspaceSplitViewController.activeBrowser`. Both read `PaneState` and write back the selection.
@MainActor
protocol FileBrowser: NSViewController {
    var pane: PaneState { get }
    /// Selected items in display order.
    var selectedItems: [FileItem] { get }
    var hasSelection: Bool { get }
    /// Runs file operations (rename, drops); set by the workspace.
    var performOperation: ((FileOperation) -> Void)? { get set }
    /// Context menu inputs, set by the workspace: whether both panes show, and the sidebar's
    /// "Add to Group ▸" item pinning the given folders.
    var isDualLayout: (() -> Bool)? { get set }
    var addToGroupItem: (([URL]) -> NSMenuItem)? { get set }
    /// Tab in the view; set by the workspace to switch panes. Returns false if not handled.
    var onTab: (() -> Bool)? { get set }
    /// False while the pane shows the other view: model updates are skipped, and caught up on when shown again.
    var isShown: Bool { get set }
    /// Gives the view keyboard focus (which makes its pane the active one).
    func focus()
    /// Selects `url` and turns its name into an editable field (Finder-style: the name without its
    /// extension is selected). Return commits, Esc cancels, clicking away commits.
    func beginRenaming(_ url: URL)
    /// Space / ⌘Y: shows or hides the Quick Look panel for the selection.
    func toggleQuickLook()
}

extension FileBrowser {
    var selectedURLs: [URL] { selectedItems.map(\.url) }

    /// Starts editing the name of the single selected item.
    func beginRenamingSelection() {
        guard let item = selectedItems.first, selectedItems.count == 1 else { return }
        beginRenaming(item.url)
    }

    /// Browses into the first selected folder (at any depth); opens selected files and packages with their default app,
    /// except that archives are extracted here instead of by Archive Utility (`AppSettings.extractsArchivesOnOpen`).
    func openSelection() {
        let selected = selectedItems
        guard selected.contains(where: \.isSymbolicLink) else {
            open(selected.map { ($0.url, $0.isFolder) })
            return
        }

        let location = pane.location
        Task {
            let targets = await FileItem.resolveOpenTargets(selected)
            guard pane.location.isSame(as: location) else { return }
            if targets.count < selected.count { NSSound.beep() }
            open(targets)
        }
    }

    /// ⌘-double-click (list and icons; the view selects just the clicked folder first): opens the selected
    /// folder in a new tab, as in Finder.
    func openSelectionInNewTab() {
        NSApp.sendAction(#selector(MainWindowController.openInNewTab(_:)), to: nil, from: self)
    }

    private func open(_ targets: [(url: URL, isFolder: Bool)]) {
        // Like the Extract command, only where the results can be shown.
        let canExtract = AppSettings.shared.extractsArchivesOnOpen && pane.currentURL != nil && !pane.isTrash
        var archives: [URL] = []
        for file in targets where !file.isFolder {
            if canExtract, Self.opensInArchiveUtility(file.url) {
                archives.append(file.url)
            } else {
                NSWorkspace.shared.open(file.url)
            }
        }
        if !archives.isEmpty { performOperation?(.extract(archives)) }
        if let folder = targets.first(where: \.isFolder) {
            pane.navigate(to: folder.url)
        }
    }

    /// Whether `url` is an archive Extract supports whose default app is macOS's Archive Utility.
    private static func opensInArchiveUtility(_ url: URL) -> Bool {
        guard Archive.stem(of: url.lastPathComponent) != nil,
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: app)?.bundleIdentifier == "com.apple.archiveutility"
    }

    /// The right-click menu's items for `selection` (`FileContextMenu`). They have no target: they go
    /// through the responder chain to `MainWindowController`, whose validation enables them. Keep the
    /// returned share picker until the menu closes: it backs the Share… item.
    func contextMenuItems(for selection: [FileItem]) -> (items: [NSMenuItem], sharePicker: NSSharingServicePicker?) {
        typealias Actions = MainWindowController
        var sharePicker: NSSharingServicePicker?
        let items = FileContextMenu.entries(
            for: selection, isDual: isDualLayout?() ?? false, isVirtual: pane.location.folderURL == nil
        ).compactMap { entry -> NSMenuItem? in
            let (title, action): (String, Selector)
            switch entry {
            case .separator: return .separator()
            case .addToGroup: return addToGroupItem?(selection.filter(\.isFolder).map(\.url))
            case .tags:
                let item = NSMenuItem(title: "Tags", action: nil, keyEquivalent: "")
                item.submenu = Self.tagsMenu(for: selection)
                return item
            case .share:
                // The system's "Share…" item: choosing it shows the share popover for the selected files.
                let picker = NSSharingServicePicker(items: selection.map(\.url))
                sharePicker = picker
                return picker.standardShareMenuItem
            case .open: (title, action) = ("Open", #selector(Actions.openSelection(_:)))
            case .openWith:
                let item = NSMenuItem(title: OpenWithMenu.itemTitle, action: nil, keyEquivalent: "")
                item.submenu = OpenWithMenu.make(for: selection)
                return item
            case .openInOtherPane: (title, action) = ("Open in Other Pane", #selector(Actions.openInOtherPane(_:)))
            case .openInNewTab: (title, action) = ("Open in New Tab", #selector(Actions.openInNewTab(_:)))
            case .showInEnclosingFolder: (title, action) = ("Show in Enclosing Folder", #selector(Actions.showInEnclosingFolder(_:)))
            case .quickLook: (title, action) = ("Quick Look", #selector(Actions.toggleQuickLook(_:)))
            case .getInfo: (title, action) = ("Get Info", #selector(Actions.getInfo(_:)))
            case .rename: (title, action) = ("Rename", #selector(Actions.renameSelection(_:)))
            case .extract: (title, action) = ("Extract", #selector(Actions.extract(_:)))
            case .compress: (title, action) = ("Compress", #selector(Actions.compress(_:)))
            case .compressWithPassword: (title, action) = ("Compress with Password…", #selector(Actions.compressWithPassword(_:)))
            case .copy: (title, action) = ("Copy", #selector(Actions.copy(_:)))
            case .copyPath: (title, action) = ("Copy as Pathname", #selector(Actions.copyPath(_:)))
            case .copyToOtherPane: (title, action) = ("Copy to Other Pane", #selector(Actions.copyToOtherPane(_:)))
            case .moveToOtherPane: (title, action) = ("Move to Other Pane", #selector(Actions.moveToOtherPane(_:)))
            case .moveToTrash: (title, action) = ("Move to Trash", #selector(Actions.moveToTrash(_:)))
            case .deleteImmediately: (title, action) = ("Delete Immediately…", #selector(Actions.deleteImmediately(_:)))
            case .newFolder: (title, action) = ("New Folder", #selector(Actions.newFolder(_:)))
            case .newFile: (title, action) = ("New File", #selector(Actions.newFile(_:)))
            case .paste: (title, action) = ("Paste", #selector(Actions.paste(_:)))
            case .pasteByMoving: (title, action) = ("Move Items Here", #selector(Actions.pasteByMoving(_:)))
            case .pasteAsSymlink: (title, action) = ("Paste as Symlink", #selector(Actions.pasteAsSymlink(_:)))
            case .refresh: (title, action) = ("Refresh", #selector(Actions.refresh(_:)))
            }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            // Alternates (same empty key equivalent, ⌥ mask) replace the item above while ⌥ is held.
            let isAlternate = [.copyPath, .compressWithPassword, .pasteByMoving, .deleteImmediately].contains(entry)
            item.keyEquivalentModifierMask = isAlternate ? .option : []
            item.isAlternate = isAlternate
            return item
        }
        return (items, sharePicker)
    }

    /// The color tags (the user's names for them), each checked when every selected item has it
    /// (mixed when some do); choosing one toggles it via `MainWindowController.toggleTag`.
    private static func tagsMenu(for selection: [FileItem]) -> NSMenu {
        let menu = NSMenu()
        let labels = NSWorkspace.shared.fileLabels
        for tag in FinderTag.sidebarTags(labels: labels, used: []) {
            let item = NSMenuItem(title: tag.name, action: #selector(MainWindowController.toggleTag(_:)), keyEquivalent: "")
            item.representedObject = tag.name
            let tagged = selection.count { $0.tags.contains(tag.name) }
            item.state = tagged == 0 ? .off : tagged == selection.count ? .on : .mixed
            if let color = tag.color?.color {
                // A colored dot in the title: the context menu doesn't show item images.
                let title = NSMutableAttributedString(string: "●  ", attributes: [.foregroundColor: color, .font: NSFont.menuFont(ofSize: 0)])
                title.append(NSAttributedString(string: tag.name, attributes: [.font: NSFont.menuFont(ofSize: 0)]))
                item.attributedTitle = title
            }
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Drops

    /// The operation a drag of `info` into `folder` would get: move vs copy per `FileDrop.transfer`;
    /// file promises (Mail, Photos, …) are always received as copies.
    func dropOperation(_ info: any NSDraggingInfo, into folder: URL) -> NSDragOperation {
        let sources = FileDrop.fileURLs(on: info.draggingPasteboard)
        guard !sources.isEmpty else {
            return info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self]) ? .copy : []
        }
        return transfer(sources, into: folder, info)?.dragOperation(allowed: info.draggingSourceOperationMask) ?? []
    }

    /// Runs the drop of `info` into `folder` (file URLs through `performOperation`, promises written by their app).
    func acceptDrop(_ info: any NSDraggingInfo, into folder: URL) -> Bool {
        let sources = FileDrop.fileURLs(on: info.draggingPasteboard)
        guard !sources.isEmpty else { return receivePromises(info, into: folder) }
        guard let transfer = transfer(sources, into: folder, info) else { return false }
        performOperation?(transfer.operation(sources, into: folder))
        return true
    }

    private func transfer(_ sources: [URL], into folder: URL, _ info: any NSDraggingInfo) -> FileDrop.Transfer? {
        FileDrop.transfer(
            sources, into: folder, allowed: info.draggingSourceOperationMask,
            optionHeld: NSEvent.modifierFlags.contains(.option), isSameVolume: FileOperationRunner.isSameVolume
        )
    }

    /// Lets the source app write its promised files into `folder`; failures show an alert.
    private func receivePromises(_ info: any NSDraggingInfo, into folder: URL) -> Bool {
        let receivers = info.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, operationQueue: promiseQueue) { [weak self] _, error in
                guard let message = error?.localizedDescription else { return }
                Task { @MainActor in self?.showDropError(message) }
            }
        }
        return !receivers.isEmpty
    }

    private func showDropError(_ message: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t receive a dropped item"
        alert.informativeText = message
        alert.beginSheetModal(for: window, completionHandler: nil)
    }
}

extension QLPreviewPanel {
    /// Shows the shared panel (it then finds its controller through the responder chain), or hides it when visible.
    static func toggleShared() {
        if sharedPreviewPanelExists(), let panel = shared(), panel.isVisible {
            panel.orderOut(nil)
        } else {
            shared()?.makeKeyAndOrderFront(nil)
        }
    }
}

private let promiseQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.qualityOfService = .userInitiated
    return queue
}()
