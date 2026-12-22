import AppKit

/// Builds the app's main menu in code (there is no nib).
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let mainMenu = NSMenu()

        let appMenu = NSMenu()
        // Standard About panel: name, icon, version and copyright come from Info.plist.
        appMenu.addItem(withTitle: "About Pairpane", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(AppUpdater.checkForUpdates(_:)), keyEquivalent: "")
            .target = AppUpdater.shared
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Install Command-Line Tool…", action: #selector(AppDelegate.installCommandLineTool(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        // Where Finder has it; handled by `MainWindowController` (through the responder chain).
        appMenu.addItem(withTitle: "Empty Trash…", action: #selector(MainWindowController.emptyTrash(_:)), keyEquivalent: "\u{8}")
            .keyEquivalentModifierMask = [.shift, .command]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Pairpane", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Pairpane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(submenuItem(appMenu))

        // File/Go/pane actions are handled by `MainWindowController` (the window's delegate, so it's
        // always in the responder chain) and act on the active pane regardless of keyboard focus.
        let openWithItem = NSMenuItem(title: OpenWithMenu.itemTitle, action: nil, keyEquivalent: "")
        let fileMenu = FileMenu(openWithItem: openWithItem)
        fileMenu.addItem(withTitle: "New Tab", action: #selector(MainWindowController.newWorkspaceTab(_:)), keyEquivalent: "t")
        fileMenu.addItem(withTitle: "Reopen Closed Tab", action: #selector(MainWindowController.reopenClosedTab(_:)), keyEquivalent: "T")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "New Folder", action: #selector(MainWindowController.newFolder(_:)), keyEquivalent: "N")
        fileMenu.addItem(withTitle: "New File", action: #selector(MainWindowController.newFile(_:)), keyEquivalent: "n")
            .keyEquivalentModifierMask = [.option, .command]
        fileMenu.addItem(withTitle: "Open", action: #selector(MainWindowController.openSelection(_:)), keyEquivalent: function(NSDownArrowFunctionKey))
        fileMenu.addItem(withTitle: "Open in New Tab", action: #selector(MainWindowController.openInNewTab(_:)), keyEquivalent: "o")
            .keyEquivalentModifierMask = [.control, .command]
        fileMenu.addItem(openWithItem)
        // Return renames, like Finder (open is ⌘↓ / double-click). Disabled while editing text.
        fileMenu.addItem(withTitle: "Rename", action: #selector(MainWindowController.renameSelection(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = []
        fileMenu.addItem(withTitle: "Quick Look", action: #selector(MainWindowController.toggleQuickLook(_:)), keyEquivalent: "y")
        fileMenu.addItem(withTitle: "Get Info", action: #selector(MainWindowController.getInfo(_:)), keyEquivalent: "i")
        fileMenu.addItem(withTitle: "Extract", action: #selector(MainWindowController.extract(_:)), keyEquivalent: "")
        fileMenu.addItem(withTitle: "Compress", action: #selector(MainWindowController.compress(_:)), keyEquivalent: "")
            .keyEquivalentModifierMask = []
        let compressWithPassword = fileMenu.addItem(
            withTitle: "Compress with Password…", action: #selector(MainWindowController.compressWithPassword(_:)), keyEquivalent: ""
        )
        compressWithPassword.keyEquivalentModifierMask = .option
        compressWithPassword.isAlternate = true
        fileMenu.addItem(.separator())
        // Titles name the chosen apps (set during validation).
        fileMenu.addItem(withTitle: "Open in Terminal", action: #selector(MainWindowController.openInTerminal(_:)), keyEquivalent: "")
        fileMenu.addItem(withTitle: "Open in Editor…", action: #selector(MainWindowController.openInEditor(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Copy to Other Pane", action: #selector(MainWindowController.copyToOtherPane(_:)), keyEquivalent: function(NSF5FunctionKey))
            .keyEquivalentModifierMask = []
        fileMenu.addItem(withTitle: "Move to Other Pane", action: #selector(MainWindowController.moveToOtherPane(_:)), keyEquivalent: function(NSF6FunctionKey))
            .keyEquivalentModifierMask = []
        fileMenu.addItem(.separator())
        // Titled Put Back while the active pane shows the Trash (set during validation).
        fileMenu.addItem(withTitle: "Move to Trash", action: #selector(MainWindowController.moveToTrash(_:)), keyEquivalent: "\u{8}")
        let delete = fileMenu.addItem(withTitle: "Delete Immediately…", action: #selector(MainWindowController.deleteImmediately(_:)), keyEquivalent: "\u{8}")
        delete.keyEquivalentModifierMask = [.option, .command]
        delete.isAlternate = true
        fileMenu.addItem(.separator())
        // Titled with the volume's name during validation.
        fileMenu.addItem(withTitle: "Eject", action: #selector(MainWindowController.ejectVolume(_:)), keyEquivalent: "e")
        mainMenu.addItem(submenuItem(fileMenu))

        // Copy/Paste use the standard selectors, so text fields handle them while editing and
        // `MainWindowController` (files on the general pasteboard) otherwise.
        let editMenu = NSMenu(title: "Edit")
        // NSWindow handles undo:/redo: with its undo manager (file operations, see `FileOperationsController`)
        // and titles them ("Undo Move to Trash").
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        // Alternates show in place of the item above while ⌥ is held (as in Finder).
        let copyPath = editMenu.addItem(withTitle: "Copy as Pathname", action: #selector(MainWindowController.copyPath(_:)), keyEquivalent: "c")
        copyPath.keyEquivalentModifierMask = [.option, .command]
        copyPath.isAlternate = true
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        // Finder's "Move Item Here".
        let moveHere = editMenu.addItem(withTitle: "Move Items Here", action: #selector(MainWindowController.pasteByMoving(_:)), keyEquivalent: "v")
        moveHere.keyEquivalentModifierMask = [.option, .command]
        moveHere.isAlternate = true
        editMenu.addItem(withTitle: "Paste as Symlink", action: #selector(MainWindowController.pasteAsSymlink(_:)), keyEquivalent: "v")
            .keyEquivalentModifierMask = [.control, .command]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        // Both focus the toolbar's search field: ⌘F to filter the active pane by name, ⌥⌘F to search its folder and subfolders.
        editMenu.addItem(withTitle: "Filter", action: #selector(MainWindowController.focusFilter(_:)), keyEquivalent: "f")
        let search = editMenu.addItem(withTitle: "Search Folder & Subfolders", action: #selector(MainWindowController.focusSearch(_:)), keyEquivalent: "f")
        search.keyEquivalentModifierMask = [.option, .command]
        mainMenu.addItem(submenuItem(editMenu))

        let viewMenu = NSMenu(title: "View")
        // The active pane's view (as in Finder); `MainWindowController` checks the current one.
        for (mode, key) in [(PaneViewMode.list, "1"), (.icons, "2")] {
            viewMenu.addItem(withTitle: "as \(mode.label)", action: #selector(MainWindowController.selectViewMode(_:)), keyEquivalent: key)
                .representedObject = mode.rawValue
        }
        viewMenu.addItem(.separator())
        // NSSplitViewController validates this item and swaps the title between
        // "Show Sidebar" / "Hide Sidebar" automatically.
        let toggleSidebar = viewMenu.addItem(
            withTitle: "Hide Sidebar",
            action: #selector(NSSplitViewController.toggleSidebar(_:)),
            keyEquivalent: "s"
        )
        toggleSidebar.keyEquivalentModifierMask = [.control, .command]
        viewMenu.addItem(withTitle: "Show Hidden Files", action: #selector(MainWindowController.toggleHiddenFiles(_:)), keyEquivalent: ".")
            .keyEquivalentModifierMask = [.shift, .command]
        viewMenu.addItem(withTitle: "Calculate All Sizes", action: #selector(MainWindowController.toggleCalculateAllSizes(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Refresh", action: #selector(MainWindowController.refresh(_:)), keyEquivalent: "r")
        // ⌥⌘2 ("two panes"): ⌥⌘D is the system Dock toggle, ⌘\ / ⌥⌘\ are 1Password globals.
        viewMenu.addItem(withTitle: "Dual Pane", action: #selector(MainWindowController.toggleDualPane(_:)), keyEquivalent: "2")
            .keyEquivalentModifierMask = [.option, .command]
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Customize Toolbar…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
        mainMenu.addItem(submenuItem(viewMenu))

        let goMenu = NSMenu(title: "Go")
        goMenu.addItem(withTitle: "Back", action: #selector(MainWindowController.goBack(_:)), keyEquivalent: "[")
        goMenu.addItem(withTitle: "Forward", action: #selector(MainWindowController.goForward(_:)), keyEquivalent: "]")
        goMenu.addItem(withTitle: "Enclosing Folder", action: #selector(MainWindowController.goToEnclosingFolder(_:)), keyEquivalent: function(NSUpArrowFunctionKey))
        goMenu.addItem(withTitle: "Go to Folder…", action: #selector(MainWindowController.goToFolder(_:)), keyEquivalent: "G")
        goMenu.addItem(withTitle: "Trash", action: #selector(MainWindowController.goToTrash(_:)), keyEquivalent: "")
        goMenu.addItem(.separator())
        // Shows Tab for discoverability only: AppKit doesn't route plain Tab through menus, so
        // `FileOutlineView` handles the key itself. Disabled while editing text.
        goMenu.addItem(withTitle: "Switch to Other Pane", action: #selector(MainWindowController.switchPane(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = []
        goMenu.addItem(withTitle: "Match Other Pane to This Folder", action: #selector(MainWindowController.matchOtherPane(_:)), keyEquivalent: "M")
        goMenu.addItem(withTitle: "Swap Panes", action: #selector(MainWindowController.swapPanes(_:)), keyEquivalent: "u")
        goMenu.addItem(.separator())
        goMenu.addItem(withTitle: "Connect to Server…", action: #selector(MainWindowController.connectToServer(_:)), keyEquivalent: "k")
        mainMenu.addItem(submenuItem(goMenu))

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(AppDelegate.closeTabOrWindow(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Show Next Tab", action: #selector(MainWindowController.nextWorkspaceTab(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = .control
        windowMenu.addItem(withTitle: "Show Previous Tab", action: #selector(MainWindowController.previousWorkspaceTab(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = [.control, .shift]
        mainMenu.addItem(submenuItem(windowMenu))
        NSApp.windowsMenu = windowMenu

        return mainMenu
    }

    /// Key equivalent string for a function key (arrows, F-keys); ⌘ is the default modifier.
    private static func function(_ functionKey: Int) -> String {
        String(utf16CodeUnits: [unichar(functionKey)], count: 1)
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.submenu = menu
        return item
    }
}

/// Refreshes Open With from the key window without creating the main window to build the menu.
@MainActor
private final class FileMenu: NSMenu, NSMenuDelegate {
    private let openWithItem: NSMenuItem

    init(openWithItem: NSMenuItem) {
        self.openWithItem = openWithItem
        super.init(title: "File")
        openWithItem.isEnabled = false
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let controller = NSApp.keyWindow?.windowController as? MainWindowController
        openWithItem.submenu = controller?.makeOpenWithMenu()
        openWithItem.isEnabled = openWithItem.hasSubmenu
    }
}
