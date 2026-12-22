import AppKit

/// Owns the app's single main window: full-size content, transparent titlebar,
/// unified toolbar, and the outer sidebar | workspace split. As the window's delegate it is always
/// in the responder chain, so it handles the File/Go/pane menu actions for the active pane.
///
/// There is exactly one instance (`shared`, created on first use; the initializer is private), and
/// its window lives for the whole app lifetime: closing only orders it out. Bring it forward with
/// `summon()` / `open(_:)`, never `showWindow`.
///
/// It also restores the saved session when created and keeps saving it (see "Session" below).
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation,
    NSSearchFieldDelegate {
    static let shared = MainWindowController(session: SessionStore())

    private let splitViewController = NSSplitViewController()
    private let sidebarItem: NSSplitViewItem
    private let workspaceTabs: WorkspaceTabs
    private let tabsView: WorkspaceTabsViewController
    private var workspaceState: WorkspaceState { workspaceTabs.selected.workspace }
    private var workspace: WorkspaceSplitViewController { tabsView.workspace }
    private let fileOperations: FileOperationsController
    private let sidebarStore: SidebarStore
    private let sidebar: SidebarViewController
    private let summoner: WindowSummoner
    private let session: SessionStore
    /// Last window frame outside full screen, and last expanded sidebar width: what the session saves.
    private var windowFrame: CGRect?
    private var sidebarWidth: Double?
    /// What was last typed into Go to Folder; prefills the next one (as Finder does). Not persisted.
    private var lastGoToFolderInput: String?
    /// Connect to Server's recent addresses, most recent first; saved with the session.
    private var recentServers: [String]
    private var sidebarResizeObserver: (any NSObjectProtocol)?
    /// Filters the active pane by name or searches its folder recursively (`searchScope`); shows the
    /// active pane's filter or search query.
    private let searchItem = NSSearchToolbarItem(itemIdentifier: MainToolbar.search)
    /// Picked from the field's magnifier menu, or by ⌘F / ⌥⌘F. Not persisted.
    private var searchScope = SearchScope.filter
    private var pendingSearch: (pane: PaneState, query: String)?
    private var searchTask: Task<Void, Never>?

    /// Restores the saved session (validated: missing folders fall back, with a banner) before the
    /// window is first shown, so it opens in its saved state; no saved session → defaults.
    private init(session: SessionStore) {
        self.session = session
        // Validate the saved paths once before anything is shown.
        let restored = session.load().map { SessionRestore.validated($0) }
        let saved = restored?.snapshot
        recentServers = saved?.recentServers ?? []

        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Pairpane"
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isRestorable = false
        // The controller keeps the window alive when the close button (or ⌘W on the last tab) hides it.
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 600, height: 360)
        let settings = AppSettings.shared
        let homePane = PaneSnapshot(
            location: .folder(.homeDirectory), backStack: [], forwardStack: [],
            sort: FileSortDescriptor(), showHidden: settings.showHiddenFiles
        )
        let tabs = WorkspaceTabs(
            restoring: saved?.workspaceTabs,
            initial: saved?.workspace ?? WorkspaceSnapshot(left: homePane, right: homePane, layout: .single, activeSide: .left, splitRatio: 0.5),
            columns: settings.fileListColumns
        )
        workspaceTabs = tabs
        let sidebarStore = SidebarStore(restoring: saved?.sidebar ?? SidebarSnapshot())
        sidebarStore.hiddenSections = settings.hiddenSidebarSections
        sidebarStore.sectionOrder = settings.sidebarSectionOrder
        sidebarStore.showsTrash = settings.showsTrashInSidebar
        self.sidebarStore = sidebarStore
        let fileOperations = FileOperationsController(window: window)
        self.fileOperations = fileOperations
        summoner = WindowSummoner(window: window)

        // `sidebarWithViewController` gives the translucent, full-height sidebar
        // that extends under the traffic lights (requires `.fullSizeContentView`).
        // Single routing point for sidebar clicks; the highlight follows the active pane's location.
        // New tabs go through `self`, which exists only once `super.init` ran.
        weak var controller: MainWindowController?
        let sidebar = SidebarViewController(
            store: sidebarStore,
            highlightedLocation: { tabs.selected.workspace.activePane.location },
            onTransfer: { fileOperations.perform($0, in: tabs.selected.workspace) }
        ) { location, target in
            let workspaceState = tabs.selected.workspace
            switch target {
            case .activePane: workspaceState.activePane.navigate(to: location)
            case .inactivePane: workspaceState.openInInactivePane(location)
            case .revealInActivePane:
                guard let url = location.folderURL else { return }
                let pane = workspaceState.activePane
                pane.navigate(to: url.deletingLastPathComponent())
                pane.selection = [url] // kept once the parent's listing contains it
            case .newTab: controller?.openInNewTab(location: location)
            }
        }
        self.sidebar = sidebar
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 160
        sidebarItem.maximumThickness = 400
        sidebarItem.canCollapse = true
        // The file lists' context menu reuses the sidebar's "Add to Group ▸".
        let initialTabID = tabs.selected.id
        let fallbacks = restored?.fallbacks ?? []
        tabsView = WorkspaceTabsViewController(tabs: tabs) { tab in
            WorkspaceSplitViewController(
                workspace: tab.workspace, fallbacks: fallbacks.filter { ($0.tabID ?? initialTabID) == tab.id },
                performOperation: { fileOperations.perform($0, in: tab.workspace) },
                addToGroupItem: { sidebar.addToGroupMenuItem(pinning: $0) }
            )
        }
        super.init(window: window)
        controller = self
        window.delegate = self
        tabsView.onAdd = { [weak self] in self?.newWorkspaceTab(nil) }
        tabsView.onSelect = { [weak self] id in self?.selectWorkspaceTab(id) }
        tabsView.onClose = { [weak self] id in self?.closeWorkspaceTab(id) }
        tabsView.onDuplicate = { [weak self] id in self?.duplicateWorkspaceTab(id) }
        tabsView.onCloseOthers = { [weak self] id in self?.closeOtherWorkspaceTabs(id) }
        tabsView.onReopenClosed = { [weak self] in self?.reopenClosedTab(nil) }

        let workspaceItem = NSSplitViewItem(viewController: tabsView)
        workspaceItem.minimumThickness = 400

        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(workspaceItem)
        window.contentViewController = splitViewController
        // Assigning contentViewController resizes the window to the VC's fitting size; restore it.
        window.setContentSize(NSSize(width: 1100, height: 700))

        // Customizable (View ▸ Customize Toolbar…, or the toolbar's context menu); AppKit saves the
        // items and display mode in UserDefaults and restores them here.
        let toolbar = NSToolbar(identifier: MainToolbar.identifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        startUpdatingDualPaneIcon(in: toolbar)
        startUpdatingViewModeControl(in: toolbar)

        if let frame = saved?.window.restorableFrame(on: NSScreen.screens.map(\.visibleFrame)) {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        if let width = saved?.window.sidebarWidth {
            window.layoutIfNeeded()
            splitViewController.splitView.setPosition(width, ofDividerAt: 0)
            sidebarWidth = width
        }
        sidebarItem.isCollapsed = saved?.window.sidebarVisible == false
        windowFrame = window.frame
        setUpSearchField()
        startRecordingRecents()
        startSavingSession()
        startApplyingSettings()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Showing the window

    /// Brings the window forward per the user's summon mode (see `WindowSummoner`).
    func summon() {
        assert(
            NSApp.windows.count(where: { $0.windowController is MainWindowController }) <= 1,
            "A second main window exists"
        )
        summoner.summon()
    }

    /// Folder opens get a workspace tab; reveals select the requested items in the current tab.
    func open(_ request: OpenRequest) {
        if request.opensFolder {
            addWorkspaceTab(opening: .folder(request.folder))
        } else {
            endTabEditing()
            let pane = workspaceState.activePane
            pane.navigate(to: request.folder)
            pane.selection = request.selection // kept once the folder's listing contains it
        }
        summon()
    }

    // MARK: Workspace tabs

    @objc func newWorkspaceTab(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        addWorkspaceTab()
    }

    private func addWorkspaceTab(opening location: PaneLocation? = nil) {
        endTabEditing()
        workspaceTabs.add(home: .homeDirectory, opening: location, columns: AppSettings.shared.fileListColumns)
        showWorkspaceTab()
    }

    private func selectWorkspaceTab(_ id: UUID) {
        guard window?.attachedSheet == nil, workspaceTabs.selected.id != id else { return }
        endTabEditing()
        workspaceTabs.select(id)
        showWorkspaceTab()
    }

    private func closeWorkspaceTab(_ id: UUID) {
        guard window?.attachedSheet == nil, hasMultipleWorkspaceTabs else { return }
        if id == workspaceTabs.selected.id { endTabEditing() }
        workspaceTabs.close(id)
        showWorkspaceTab()
    }

    /// ⇧⌘T: the most recently closed tab (this launch), back where it was.
    @objc func reopenClosedTab(_ sender: Any?) {
        guard window?.attachedSheet == nil, workspaceTabs.canReopenClosedTab else { return }
        endTabEditing()
        workspaceTabs.reopenClosedTab(columns: AppSettings.shared.fileListColumns)
        showWorkspaceTab()
    }

    private func duplicateWorkspaceTab(_ id: UUID) {
        guard window?.attachedSheet == nil else { return }
        endTabEditing()
        workspaceTabs.duplicate(id, columns: AppSettings.shared.fileListColumns)
        showWorkspaceTab()
    }

    private func closeOtherWorkspaceTabs(_ id: UUID) {
        guard window?.attachedSheet == nil else { return }
        endTabEditing()
        workspaceTabs.closeOthers(id)
        showWorkspaceTab()
    }

    var hasMultipleWorkspaceTabs: Bool { workspaceTabs.tabs.count > 1 }

    func closeTabOrWindow(_ sender: Any?) {
        if hasMultipleWorkspaceTabs {
            closeWorkspaceTab(workspaceTabs.selected.id)
        } else {
            window?.performClose(sender)
        }
    }

    @objc func nextWorkspaceTab(_ sender: Any?) { cycleWorkspaceTab(backwards: false) }
    @objc func previousWorkspaceTab(_ sender: Any?) { cycleWorkspaceTab(backwards: true) }

    @discardableResult
    fileprivate func cycleWorkspaceTab(backwards: Bool) -> Bool {
        guard window?.attachedSheet == nil, hasMultipleWorkspaceTabs else { return false }
        endTabEditing()
        workspaceTabs.cycle(backwards: backwards)
        showWorkspaceTab()
        return true
    }

    private func endTabEditing() {
        // End any field editor while its tab still owns the window commands.
        if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
        finishPendingSearch()
    }

    private func showWorkspaceTab() {
        tabsView.showSelection()
        syncSearchField()
    }

    /// Feeds every folder either pane shows (including the restored ones at launch) into the
    /// sidebar's Recent Folders. Tag views aren't folders, so they aren't recorded; nor is the Trash (a Favorite).
    private func startRecordingRecents() {
        let tabs = workspaceTabs, sidebarStore = sidebarStore
        for side in [PaneSide.left, .right] {
            Task {
                for await url in Observations({ tabs.selected.workspace.pane(side).currentURL }) {
                    if let url, !Trash.isTrash(url) { sidebarStore.recordVisit(url) }
                }
            }
        }
    }

    /// Applies sidebar settings live and updates both panes of every tab when the hidden-files setting changes.
    private func startApplyingSettings() {
        let settings = AppSettings.shared, tabs = workspaceTabs, sidebarStore = sidebarStore
        Task {
            for await hidden in Observations({ settings.hiddenSidebarSections }) {
                if sidebarStore.hiddenSections != hidden { sidebarStore.hiddenSections = hidden }
            }
        }
        Task {
            for await order in Observations({ settings.sidebarSectionOrder }) {
                if sidebarStore.sectionOrder != order { sidebarStore.sectionOrder = order }
            }
        }
        Task {
            for await showsTrash in Observations({ settings.showsTrashInSidebar }) {
                if sidebarStore.showsTrash != showsTrash { sidebarStore.showsTrash = showsTrash }
            }
        }
        Task {
            for await showHidden in Observations({ settings.showHiddenFiles }).dropFirst() {
                for tab in tabs.tabs {
                    tab.workspace.left.showHidden = showHidden
                    tab.workspace.right.showHidden = showHidden
                }
            }
        }
        // Also for tabs added later.
        Task {
            for await (calculates, tabs) in Observations({ (settings.calculatesFolderSizes, tabs.tabs) }) {
                for tab in tabs {
                    tab.workspace.left.calculatesFolderSizes = calculates
                    tab.workspace.right.calculatesFolderSizes = calculates
                }
            }
        }
        // Panes load the fields their shown columns need and leave a sort whose column got hidden.
        Task {
            for await columns in Observations({ settings.fileListColumns }) {
                for tab in tabs.tabs {
                    for pane in [tab.workspace.left, tab.workspace.right] {
                        if pane.extras != columns.extras { pane.extras = columns.extras }
                        let sort = columns.applicableSort(pane.sort)
                        if pane.sort != sort { pane.sort = sort }
                    }
                }
            }
        }
    }

    // MARK: Filter & search

    /// What the toolbar search field does.
    enum SearchScope: String {
        /// The active pane's inline name filter (`PaneState.filter`), instant.
        case filter
        /// A recursive search of the active pane's folder (`PaneState.search`), debounced.
        case subfolders
    }

    /// The field reflects the active pane's filter or search query while it is idle; the magnifier menu
    /// picks the scope. Tag views can't be searched, so there the field filters.
    private func setUpSearchField() {
        let field = searchItem.searchField
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(searchFieldChanged(_:))
        field.delegate = self
        let menu = NSMenu()
        for (title, scope) in [("Filter", SearchScope.filter), ("Search Subfolders", .subfolders)] {
            let item = menu.addItem(withTitle: title, action: #selector(selectSearchScope(_:)), keyEquivalent: "")
            item.representedObject = scope.rawValue
            item.target = self // checked through `validateMenuItem`
        }
        field.searchMenuTemplate = menu
        syncSearchField()
        let tabs = workspaceTabs
        Task { [weak self] in
            for await _ in Observations({
                let pane = tabs.selected.workspace.activePane
                _ = (pane.location, pane.filter)
            }) {
                self?.syncSearchField()
            }
        }
    }

    @objc private func searchFieldChanged(_ sender: NSSearchField) {
        guard searchScope == .subfolders else {
            workspaceState.activePane.filter = sender.stringValue
            return
        }
        pendingSearch = (workspaceState.activePane, sender.stringValue)
        searchTask?.cancel()
        if sender.stringValue.isEmpty || sender.currentEditor() == nil {
            finishPendingSearch()
            return
        }
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.finishPendingSearch()
        }
    }

    private func finishPendingSearch() {
        searchTask?.cancel()
        searchTask = nil
        guard let search = pendingSearch else { return }
        pendingSearch = nil
        search.pane.search(search.query)
    }

    /// Switches the field's scope, carrying its text over: the active pane leaves search results for its
    /// folder to filter it, or drops its filter to search.
    private func setSearchScope(_ scope: SearchScope) {
        guard scope != searchScope else { return }
        searchTask?.cancel()
        pendingSearch = nil
        searchScope = scope
        let text = searchItem.searchField.stringValue
        let pane = workspaceState.activePane
        switch scope {
        case .filter:
            pane.search("") // back to the folder
            pane.filter = text
        case .subfolders:
            pane.filter = ""
            pane.search(text)
        }
        syncSearchField()
    }

    /// The field's magnifier menu (`representedObject` is the scope).
    @objc func selectSearchScope(_ sender: NSMenuItem) {
        guard let scope = (sender.representedObject as? String).flatMap(SearchScope.init(rawValue:)) else { return }
        setSearchScope(scope)
    }

    /// Leaves the text alone while it's being edited (a late update would eat keystrokes); an invalid
    /// regex filter shows in red.
    private func syncSearchField() {
        let field = searchItem.searchField
        let pane = workspaceState.activePane
        if pane.location.baseFolder == nil { searchScope = .filter }
        field.placeholderString = searchScope == .filter ? "Filter" : "Search Subfolders"
        field.textColor = searchScope == .filter && PaneState.isInvalidFilter(pane.filter) ? .systemRed : .labelColor
        guard field.currentEditor() == nil else { return }
        let text = switch (searchScope, pane.location) {
        case (.filter, _): pane.filter
        case (.subfolders, .search(let query, _)): query
        case (.subfolders, _): ""
        }
        if field.stringValue != text { field.stringValue = text }
    }

    /// Return and ↓ move focus to the list (searching right away). Esc clears a filter and returns to the
    /// list; for a search the field's own Esc clears it, which returns to the folder.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchItem.searchField else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)) where searchScope == .filter:
            searchItem.searchField.stringValue = ""
            workspaceState.activePane.filter = ""
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            searchFieldChanged(searchItem.searchField)
            finishPendingSearch()
        default:
            return false
        }
        workspace.activeBrowser.focus()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSSearchField === searchItem.searchField else { return }
        finishPendingSearch()
        syncSearchField()
    }

    // MARK: Session

    /// The state to save: window geometry and sidebar split tracked here, plus the models' snapshots.
    private var sessionSnapshot: SessionSnapshot {
        SessionSnapshot(
            window: WindowSnapshot(frame: windowFrame, sidebarVisible: !sidebarItem.isCollapsed, sidebarWidth: sidebarWidth),
            workspace: workspaceState.snapshot,
            sidebar: sidebarStore.snapshot,
            workspaceTabs: workspaceTabs.snapshot,
            recentServers: recentServers
        )
    }

    /// Writes the current session synchronously; called from `applicationWillTerminate`.
    func saveSessionNow() {
        session.scheduleSave(sessionSnapshot)
        session.flush()
    }

    private func scheduleSessionSave() {
        session.scheduleSave(sessionSnapshot)
    }

    /// Debounced save on every relevant change. Model state (navigation, history, layout, active
    /// pane, split ratio, sort, hidden files, selection, groups, collapsed sections) is observed;
    /// window moves/resizes come through the window delegate and sidebar resizes/toggles through
    /// the outer split view's resize notification.
    private func startSavingSession() {
        let tabs = workspaceTabs, sidebarStore = sidebarStore
        Task { [weak self] in
            for await _ in Observations({ (tabs.snapshot, sidebarStore.snapshot) }) {
                self?.scheduleSessionSave()
            }
        }
        sidebarResizeObserver = NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: splitViewController.splitView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sidebarDidResize() }
        }
    }

    private func sidebarDidResize() {
        // Collapsed (or mid-collapse) widths aren't worth keeping: expanding restores the last real one.
        let width = sidebarItem.viewController.view.frame.width
        if !sidebarItem.isCollapsed, width >= sidebarItem.minimumThickness { sidebarWidth = width }
        scheduleSessionSave()
    }

    /// File operation undo/redo (Edit > Undo ⌘Z); text fields being edited share it for typing.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { fileOperations.undoManager }

    /// Pauses sidebar disk polling while the window can't be seen (closing only hides it).
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        sidebarStore.setOnScreen(window.occlusionState.contains(.visible))
    }

    /// Catches up with changes FSEvents misses on network volumes (made by other computers).
    func windowDidBecomeKey(_ notification: Notification) {
        let workspace = workspaceState
        for pane in workspace.layout == .dual ? [workspace.left, workspace.right] : [workspace.left] {
            pane.reloadIfOnNetworkVolume()
        }
    }

    func windowDidMove(_ notification: Notification) { windowFrameDidChange() }
    func windowDidResize(_ notification: Notification) { windowFrameDidChange() }

    private func windowFrameDidChange() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        windowFrame = window.frame
        scheduleSessionSave()
    }

    // MARK: Menu actions (always on the active pane)

    @objc func openSelection(_ sender: Any?) { workspace.activeBrowser.openSelection() }

    func makeOpenWithMenu() -> OpenWithMenu? {
        OpenWithMenu.make(for: workspace.activeBrowser.selectedItems)
    }

    @objc func openWith(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? OpenWithMenu.Choice,
              let window, window.attachedSheet == nil else { return }
        Task {
            let application: URL
            if let chosen = choice.application {
                application = chosen
            } else {
                let panel = ExternalApp.pickerPanel(message: "Choose the app to open the selected files.", prompt: "Open")
                guard await panel.beginSheetModal(for: window) == .OK, let picked = panel.url else { return }
                application = picked
            }

            do {
                try await NSWorkspace.shared.open(choice.files, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                window.presentError(error)
            }
        }
    }

    /// File list context menu: shows the first selected folder in the other pane (switching to dual).
    @objc func openInOtherPane(_ sender: Any?) {
        guard let folder = workspace.activeBrowser.selectedItems.first(where: \.isFolder) else { return }
        workspaceState.openInInactivePane(.folder(folder.url))
    }

    /// File ▸ Open in New Tab (⌃⌘O), the context menu and ⌘-double-click: the first selected folder in a new tab.
    @objc func openInNewTab(_ sender: Any?) {
        guard let folder = workspace.activeBrowser.selectedItems.first(where: \.isFolder) else { return }
        openInNewTab(location: .folder(folder.url))
    }

    /// Opens `location` in a new tab (⌘-click in the sidebar). Ignored while a sheet is up.
    private func openInNewTab(location: PaneLocation) {
        guard window?.attachedSheet == nil else { return }
        addWorkspaceTab(opening: location)
    }

    /// Context menu in a tag or search view: opens the first selected item's folder in the active pane
    /// and selects the selected items that live there.
    @objc func showInEnclosingFolder(_ sender: Any?) {
        let urls = workspace.activeBrowser.selectedURLs
        guard let parent = urls.first?.deletingLastPathComponent() else { return }
        let pane = workspaceState.activePane
        pane.navigate(to: parent)
        // Kept once the parent's listing contains them.
        pane.selection = Set(urls.filter { $0.deletingLastPathComponent().path == parent.path })
    }

    /// Context menu Tags ▸ item (`representedObject`: the tag name): toggles the tag on the selection, undoably.
    @objc func toggleTag(_ sender: Any?) {
        guard let tag = (sender as? NSMenuItem)?.representedObject as? String else { return }
        let changes = TagChange.toggling(tag, on: workspace.activeBrowser.selectedItems.map { ($0.url, $0.tags) })
        guard !changes.isEmpty else { return }
        fileOperations.perform(.setTags(changes), in: workspaceState)
    }

    /// Quick Look finds its controller through the responder chain, so focus the active list first.
    @objc func toggleQuickLook(_ sender: Any?) {
        let list = workspace.activeBrowser
        list.focus()
        list.toggleQuickLook()
    }

    @objc func goBack(_ sender: Any?) { workspaceState.activePane.goBack() }
    @objc func goForward(_ sender: Any?) { workspaceState.activePane.goForward() }
    @objc func goToEnclosingFolder(_ sender: Any?) { workspaceState.activePane.goUp() }
    @objc func goToTrash(_ sender: Any?) { workspaceState.activePane.navigate(to: Trash.home) }

    /// Asks for a path in a sheet and shows it in the active pane: a folder is opened, a file or
    /// package is revealed in its folder. Relative paths start at the active pane's folder (else Home).
    @objc func goToFolder(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        let pane = workspaceState.activePane
        let base = pane.currentURL ?? URL.homeDirectory
        let alert = NSAlert()
        alert.messageText = "Go to Folder"
        alert.informativeText = "Enter a path, e.g. ~/Documents or /usr/local."
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: lastGoToFolderInput ?? base.path(percentEncoded: false))
        field.frame.size.width = 320
        field.placeholderString = "Path"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            lastGoToFolderInput = field.stringValue
            guard let url = OpenRequest.typedURL(field.stringValue, relativeTo: base).map(OpenRequest.resolvingParentSymlinks),
                  let request = OpenRequest(urls: [url], kind: OpenRequest.diskKind(of:)) else {
                let missing = NSAlert()
                missing.messageText = "The folder “\(field.stringValue)” can’t be found."
                await missing.beginSheetModal(for: window)
                return
            }
            pane.navigate(to: request.folder)
            pane.selection = request.selection // kept once the folder's listing contains it
        }
    }

    /// ⌘K: asks for a server address in a sheet (recent ones in its pop-up list), mounts the share and shows
    /// it in the active pane. The system asks for credentials if the server needs them.
    @objc func connectToServer(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Connect to Server"
        alert.informativeText = "Enter a server address, e.g. smb://server/share. Addresses without a protocol use SMB."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        field.placeholderString = "smb://server/share"
        field.completes = true
        field.addItems(withObjectValues: recentServers)
        field.stringValue = recentServers.first ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let pane = workspaceState.activePane
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            let failure = NSAlert()
            guard let url = ServerConnection.url(from: field.stringValue) else {
                failure.messageText = "“\(field.stringValue)” isn’t a server address."
                failure.informativeText = "Enter an address like smb://server/share."
                return await failure.beginSheetModal(for: window)
            }
            do {
                let volume = try await ServerConnection.mount(url)
                recentServers = ServerConnection.recording(url, in: recentServers)
                scheduleSessionSave()
                pane.navigate(to: volume)
            } catch let error as ServerConnection.MountError where error.isCancellation {
                return
            } catch {
                failure.messageText = "There was a problem connecting to the server “\(url.host() ?? field.stringValue)”."
                failure.informativeText = error.localizedDescription
                await failure.beginSheetModal(for: window)
            }
        }
    }

    @objc func toggleDualPane(_ sender: Any?) { workspaceState.toggleLayout() }
    @objc func switchPane(_ sender: Any?) { workspace.switchPane() }
    @objc func matchOtherPane(_ sender: Any?) { workspaceState.matchInactivePaneToActive() }
    @objc func swapPanes(_ sender: Any?) { workspaceState.swapPanes() }
    /// ⇧⌘. / toolbar: shows or hides dotfiles and hidden items in the active pane (saved per pane).
    @objc func toggleHiddenFiles(_ sender: Any?) { workspaceState.activePane.showHidden.toggle() }
    /// View ▸ Calculate All Sizes: a setting for every pane.
    @objc func toggleCalculateAllSizes(_ sender: Any?) { AppSettings.shared.calculatesFolderSizes.toggle() }
    /// ⌘F / ⌥⌘F: focuses the toolbar's search field (expanding it if the toolbar collapsed it) to filter
    /// the active pane / search its folder and subfolders.
    @objc func focusFilter(_ sender: Any?) {
        setSearchScope(.filter)
        searchItem.beginSearchInteraction()
    }
    @objc func focusSearch(_ sender: Any?) {
        setSearchScope(.subfolders)
        searchItem.beginSearchInteraction()
    }

    /// View ▸ as List / as Icons (⌘1 / ⌘2; the item's `representedObject` is the mode) and the toolbar's
    /// view control (segment = index in `PaneViewMode.allCases`): sets the active pane's view mode.
    @objc func selectViewMode(_ sender: Any?) {
        let modes = PaneViewMode.allCases
        let mode: PaneViewMode? = switch sender {
        case let group as NSToolbarItemGroup: modes.indices.contains(group.selectedIndex) ? modes[group.selectedIndex] : nil
        case let item as NSMenuItem: (item.representedObject as? String).flatMap(PaneViewMode.init(rawValue:))
        default: nil
        }
        if let mode { workspaceState.activePane.viewMode = mode }
    }

    /// Sort By menu (toolbar): sorts the active pane by the item's key, keeping the direction.
    @objc func sortByKey(_ sender: NSMenuItem) {
        guard let key = (sender.representedObject as? String).flatMap(FileSortKey.init(rawValue:)) else { return }
        workspaceState.activePane.sort.key = key
    }

    /// Sort By menu (toolbar): Ascending (tag 1) or Descending (tag 0) for the active pane.
    @objc func sortDirection(_ sender: NSMenuItem) {
        workspaceState.activePane.sort.ascending = sender.tag == 1
    }

    // MARK: File operation actions (active pane)

    private var selectedURLs: [URL] { workspace.activeBrowser.selectedURLs }

    @objc func copyToOtherPane(_ sender: Any?) {
        guard let folder = workspaceState.inactivePane.currentURL else { return }
        fileOperations.perform(.copy(selectedURLs, into: folder), in: workspaceState)
    }

    @objc func moveToOtherPane(_ sender: Any?) {
        guard let folder = workspaceState.inactivePane.currentURL else { return }
        fileOperations.perform(.move(selectedURLs, into: folder), in: workspaceState)
    }

    /// ⌘C: the selection as file URLs on the general pasteboard, which Finder and other apps paste.
    @objc func copy(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(selectedURLs as [NSURL])
    }

    /// ⌘V: copies the pasteboard's files into the active pane's folder.
    @objc func paste(_ sender: Any?) {
        guard let folder = workspaceState.activePane.currentURL else { return }
        fileOperations.perform(.copy(FileDrop.fileURLs(on: .general), into: folder), in: workspaceState)
    }

    /// ⌥⌘V: moves the pasteboard's files into the active pane's folder (Finder's "Move Item Here").
    @objc func pasteByMoving(_ sender: Any?) {
        guard let folder = workspaceState.activePane.currentURL else { return }
        fileOperations.perform(.move(FileDrop.fileURLs(on: .general), into: folder), in: workspaceState)
    }

    /// ⌃⌘V: creates symbolic links to the pasteboard's files in the active pane's folder.
    @objc func pasteAsSymlink(_ sender: Any?) {
        guard let folder = workspaceState.activePane.currentURL else { return }
        fileOperations.perform(.symlink(FileDrop.fileURLs(on: .general), into: folder), in: workspaceState)
    }

    /// The selection, else the active pane's folder (none in a virtual folder).
    private var selectionOrFolder: [URL] {
        selectedURLs.isEmpty ? [workspaceState.activePane.currentURL].compactMap(\.self) : selectedURLs
    }

    /// ⌥⌘C: POSIX paths of the selection (or of the folder when nothing is selected), one per line.
    @objc func copyPath(_ sender: Any?) {
        let urls = selectionOrFolder
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    /// ⇧⌘N: creates "untitled folder" in the active pane and starts renaming it.
    @objc func newFolder(_ sender: Any?) { createAndRename { .newFolder(in: $0) } }

    /// ⌥⌘N: creates an empty "untitled.txt" and starts renaming it.
    @objc func newFile(_ sender: Any?) { createAndRename { .newFile(in: $0) } }

    /// Runs `operation` (a new folder/file) in the active pane's folder, then renames the result.
    private func createAndRename(_ operation: (URL) -> FileOperation) {
        let workspaceState = workspaceState
        let list = workspace.activeBrowser
        guard let folder = workspaceState.activePane.currentURL else { return }
        list.focus()
        workspaceState.activePane.filter = "" // the new item must be visible to be renamed
        let operation = operation(folder)
        Task {
            guard let created = await fileOperations.run(operation, in: workspaceState)?.first,
                  workspace.activeBrowser === list else { return }
            list.beginRenaming(created)
        }
    }

    @objc func renameSelection(_ sender: Any?) {
        workspace.activeBrowser.focus()
        workspace.activeBrowser.beginRenamingSelection()
    }

    /// ⌘I: an info window for each selected item (or for the pane's folder when nothing is selected).
    @objc func getInfo(_ sender: Any?) {
        let sidebarStore = sidebarStore
        InfoWindowController.show(selectionOrFolder) { sidebarStore.availableTags }
    }

    /// Extracts each selected archive next to itself; encrypted ones ask for their password.
    @objc func extract(_ sender: Any?) { fileOperations.perform(.extract(selectedURLs), in: workspaceState) }
    /// Zips the selection next to it (`Name.zip`, `Archive.zip` for several items).
    @objc func compress(_ sender: Any?) { fileOperations.perform(.compress(selectedURLs), in: workspaceState) }
    /// ⌥ alternate of Compress: asks for a password first and makes an encrypted zip.
    @objc func compressWithPassword(_ sender: Any?) { fileOperations.askPasswordAndCompress(selectedURLs, in: workspaceState) }

    /// ⌘⌫. In the Trash it puts the selection back where it was trashed from instead, as in Finder.
    @objc func moveToTrash(_ sender: Any?) {
        if workspaceState.activePane.isTrash {
            fileOperations.putBack(selectedURLs, in: workspaceState)
        } else {
            fileOperations.confirmAndTrash(selectedURLs, in: workspaceState)
        }
    }
    /// ⌥⌘⌫ (⌥ alternate of Move to Trash): permanently deletes the selection after a confirmation.
    @objc func deleteImmediately(_ sender: Any?) { fileOperations.confirmAndDelete(selectedURLs, in: workspaceState) }
    @objc func refresh(_ sender: Any?) { workspaceState.activePane.refresh() }
    /// ⇧⌘⌫ (app menu): permanently deletes everything in the Trash, every volume's, after a confirmation.
    @objc func emptyTrash(_ sender: Any?) { fileOperations.confirmAndEmptyTrash(in: workspaceState) }

    // MARK: Eject

    /// The ejectable volume holding the first selected item, else the active pane's folder.
    private var volumeToEject: SidebarItem? {
        (selectedURLs.first ?? workspaceState.activePane.currentURL)
            .flatMap { SidebarStore.ejectableDevice(containing: $0, in: sidebarStore.devices) }
    }

    @objc func ejectVolume(_ sender: Any?) {
        guard let volume = volumeToEject else { return }
        sidebar.eject(volume)
    }

    // MARK: Open in Terminal / Editor

    /// The single selected folder, else the active pane's folder (see `ExternalApp.folder`).
    private var folderForExternalApp: URL? {
        ExternalApp.folder(selection: workspace.activeBrowser.selectedItems, current: workspaceState.activePane.currentURL)
    }

    @objc func openInTerminal(_ sender: Any?) { openFolder(in: .terminal) }
    @objc func openInEditor(_ sender: Any?) { openFolder(in: .editor) }

    /// Opens the folder in the chosen app. With no app chosen yet (the editor's first use), asks
    /// for one first and remembers it.
    private func openFolder(in app: ExternalApp) {
        guard let folder = folderForExternalApp, let window else { return }
        Task {
            let appURL: URL
            if let chosen = app.appURL() {
                appURL = chosen
            } else {
                guard let picked = await pickApp(for: app, in: window) else { return }
                appURL = picked
            }
            do {
                try await NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                window.presentError(error)
            }
        }
    }

    /// Asks for an app in a sheet over /Applications and stores it as `app`'s choice; nil if cancelled.
    private func pickApp(for app: ExternalApp, in window: NSWindow) async -> URL? {
        let panel = ExternalApp.pickerPanel()
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url, AppSettings.shared.choose(url, for: app) else { return nil }
        return url
    }

    // MARK: Validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleDualPane(_:)) {
            menuItem.state = workspaceState.layout == .dual ? .on : .off
        }
        if menuItem.action == #selector(toggleHiddenFiles(_:)) {
            menuItem.state = workspaceState.activePane.showHidden ? .on : .off
        }
        if menuItem.action == #selector(toggleCalculateAllSizes(_:)) {
            menuItem.state = AppSettings.shared.calculatesFolderSizes ? .on : .off
        }
        if menuItem.action == #selector(selectSearchScope(_:)) {
            let scope = (menuItem.representedObject as? String).flatMap(SearchScope.init(rawValue:))
            menuItem.state = scope == searchScope ? .on : .off
            return scope == .filter || workspaceState.activePane.location.baseFolder != nil
        }
        if menuItem.action == #selector(selectViewMode(_:)) {
            menuItem.state = menuItem.representedObject as? String == workspaceState.activePane.viewMode.rawValue ? .on : .off
        }
        if menuItem.action == #selector(moveToTrash(_:)) {
            menuItem.title = workspaceState.activePane.isTrash ? "Put Back" : "Move to Trash"
        }
        if menuItem.action == #selector(openInTerminal(_:)) { menuItem.title = ExternalApp.terminal.menuTitle() }
        if menuItem.action == #selector(openInEditor(_:)) { menuItem.title = ExternalApp.editor.menuTitle() }
        if menuItem.action == #selector(ejectVolume(_:)) { menuItem.title = volumeToEject.map { "Eject “\($0.title)”" } ?? "Eject" }
        let sort = workspaceState.activePane.sort
        if menuItem.action == #selector(sortByKey(_:)) {
            let key = (menuItem.representedObject as? String).flatMap(FileSortKey.init(rawValue:))
            menuItem.state = key == sort.key ? .on : .off
            // Only shown columns can be sorted by.
            menuItem.isHidden = key.map { !AppSettings.shared.fileListColumns.isShown($0.column) } ?? true
        }
        if menuItem.action == #selector(sortDirection(_:)) {
            menuItem.state = (menuItem.tag == 1) == sort.ascending ? .on : .off
        }
        return canPerform(menuItem.action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        // Toolbar buttons have no on state; the symbol shows whether hidden files are visible.
        if item.action == #selector(toggleHiddenFiles(_:)) {
            let symbol = workspaceState.activePane.showHidden ? "eye" : "eye.slash"
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label)
        }
        if item.action == #selector(moveToTrash(_:)) {
            item.toolTip = workspaceState.activePane.isTrash ? "Put Back (⌘⌫)" : "Move to Trash (⌘⌫)"
        }
        if item.action == #selector(openInTerminal(_:)) { item.toolTip = ExternalApp.terminal.menuTitle() }
        if item.action == #selector(openInEditor(_:)) { item.toolTip = ExternalApp.editor.menuTitle() }
        return canPerform(item.action)
    }

    /// Shared by menu and toolbar validation. Actions that create items in a pane's folder are
    /// disabled while it shows a virtual folder (tag, search results) or the Trash.
    private func canPerform(_ action: Selector?) -> Bool {
        let pane = workspaceState.activePane
        let isDual = workspaceState.layout == .dual
        let hasSelection = workspace.activeBrowser.hasSelection
        // Keys like Tab, Return and ⌘⌫ must keep working in text fields: a disabled item lets the key through.
        let isEditingText = window?.firstResponder is NSText
        switch action {
        case #selector(newWorkspaceTab(_:)), #selector(emptyTrash(_:)), #selector(connectToServer(_:)): return window?.attachedSheet == nil
        case #selector(reopenClosedTab(_:)): return window?.attachedSheet == nil && workspaceTabs.canReopenClosedTab
        case #selector(ejectVolume(_:)): return window?.attachedSheet == nil && volumeToEject != nil
        case #selector(nextWorkspaceTab(_:)), #selector(previousWorkspaceTab(_:)):
            return window?.attachedSheet == nil && hasMultipleWorkspaceTabs
        case #selector(openSelection(_:)), #selector(toggleQuickLook(_:)), #selector(copy(_:)): return hasSelection
        case #selector(toggleTag(_:)): return hasSelection
        case #selector(showInEnclosingFolder(_:)): return hasSelection && pane.currentURL == nil
        case #selector(openInOtherPane(_:)): return workspace.activeBrowser.selectedItems.contains(where: \.isFolder)
        case #selector(openInNewTab(_:)):
            return window?.attachedSheet == nil && workspace.activeBrowser.selectedItems.contains(where: \.isFolder)
        case #selector(goBack(_:)): return pane.canGoBack
        case #selector(goForward(_:)): return pane.canGoForward
        case #selector(goToEnclosingFolder(_:)): return pane.canGoUp
        case #selector(switchPane(_:)): return isDual && !isEditingText
        case #selector(matchOtherPane(_:)), #selector(swapPanes(_:)): return isDual
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)):
            return isDual && hasSelection && !isEditingText && workspaceState.inactivePane.currentURL != nil
                && !workspaceState.inactivePane.isTrash
        case #selector(paste(_:)), #selector(pasteByMoving(_:)), #selector(pasteAsSymlink(_:)):
            // Text fields take a plain Paste themselves, but not these two.
            if isEditingText, action != #selector(paste(_:)) { return false }
            return pane.currentURL != nil && !pane.isTrash
                && NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        case #selector(newFolder(_:)), #selector(newFile(_:)): return pane.currentURL != nil && !pane.isTrash
        // The user may have removed the field from the toolbar.
        case #selector(focusFilter(_:)): return window?.toolbar?.items.contains(searchItem) == true
        case #selector(focusSearch(_:)):
            return pane.location.baseFolder != nil && window?.toolbar?.items.contains(searchItem) == true
        case #selector(copyPath(_:)), #selector(getInfo(_:)): return hasSelection || pane.currentURL != nil
        case #selector(openInTerminal(_:)), #selector(openInEditor(_:)): return folderForExternalApp != nil
        case #selector(renameSelection(_:)): return workspace.activeBrowser.selectedURLs.count == 1 && !isEditingText
        case #selector(moveToTrash(_:)), #selector(deleteImmediately(_:)): return hasSelection && !isEditingText
        case #selector(extract(_:)):
            return pane.currentURL != nil && !pane.isTrash && !isEditingText && FileContextMenu.canExtract(workspace.activeBrowser.selectedItems)
        case #selector(compress(_:)), #selector(compressWithPassword(_:)):
            return pane.currentURL != nil && !pane.isTrash && !isEditingText && Archive.folder(of: selectedURLs) != nil
        default: return true
        }
    }

    // MARK: NSToolbarDelegate

    private func startUpdatingDualPaneIcon(in toolbar: NSToolbar) {
        let tabs = workspaceTabs
        Task { [weak toolbar] in
            for await layout in Observations({ tabs.selected.workspace.layout }) {
                guard let toolbar else { break }
                guard let item = toolbar.items.first(where: { $0.itemIdentifier == ToolbarButton.dualPane.identifier }) else { continue }
                let spec = ToolbarButton.dualPane.spec(for: layout)
                item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
            }
        }
    }

    /// Keeps the view control's segment on the active pane's view mode.
    private func startUpdatingViewModeControl(in toolbar: NSToolbar) {
        let tabs = workspaceTabs
        Task { [weak toolbar] in
            for await mode in Observations({ tabs.selected.workspace.activePane.viewMode }) {
                guard let toolbar else { break }
                let group = toolbar.items.first { $0.itemIdentifier == ToolbarButton.viewMode.identifier } as? NSToolbarItemGroup
                group?.selectedIndex = PaneViewMode.allCases.firstIndex(of: mode) ?? 0
            }
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { MainToolbar.defaultItems }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { MainToolbar.allowedItems }

    /// `flag` is false for the customization palette's copies: they get fresh items, so the live
    /// search field isn't moved into the palette.
    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case MainToolbar.search:
            return flag ? searchItem : NSSearchToolbarItem(itemIdentifier: itemIdentifier)
        case MainToolbar.sort:
            return makeSortItem()
        default:
            // System identifiers are handled by AppKit.
            guard let button = ToolbarButton(rawValue: itemIdentifier.rawValue) else { return nil }
            let spec = button.spec(for: workspaceState.layout)
            if button == .viewMode { return makeViewModeItem(spec) }
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = spec.label
            item.toolTip = spec.toolTip
            item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
            item.isBordered = true
            item.target = self // validated through `validateToolbarItem`
            item.action = spec.action
            return item
        }
    }

    /// Segmented List | Icons control; the selected segment follows the active pane (`startUpdatingViewModeControl`).
    private func makeViewModeItem(_ spec: (label: String, symbol: String, action: Selector, toolTip: String)) -> NSToolbarItem {
        let modes = PaneViewMode.allCases
        let group = NSToolbarItemGroup(
            itemIdentifier: ToolbarButton.viewMode.identifier,
            images: modes.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.label) ?? NSImage() },
            selectionMode: .selectOne, labels: modes.map(\.label), target: self, action: spec.action
        )
        group.label = spec.label
        group.paletteLabel = spec.label
        group.toolTip = spec.toolTip
        group.selectedIndex = modes.firstIndex(of: workspaceState.activePane.viewMode) ?? 0
        return group
    }

    /// Pull-down of the sort keys and directions; check marks come from `validateMenuItem`.
    private func makeSortItem() -> NSToolbarItem {
        let menu = NSMenu()
        for key in FileSortKey.allCases {
            let item = menu.addItem(withTitle: key.title, action: #selector(sortByKey(_:)), keyEquivalent: "")
            item.representedObject = key.rawValue
            item.target = self
        }
        menu.addItem(.separator())
        for (title, tag) in [("Ascending", 1), ("Descending", 0)] {
            let item = menu.addItem(withTitle: title, action: #selector(sortDirection(_:)), keyEquivalent: "")
            item.tag = tag
            item.target = self
        }
        let item = NSMenuToolbarItem(itemIdentifier: MainToolbar.sort)
        item.label = "Sort By"
        item.toolTip = "Sort the active pane"
        item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort By")
        item.menu = menu
        return item
    }
}

/// Handles modified Tab before the window's key-view loop consumes it.
@MainActor
private final class MainWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
        if event.keyCode == 48, modifiers == .control || modifiers == [.control, .shift],
           let controller = windowController as? MainWindowController,
           controller.cycleWorkspaceTab(backwards: modifiers.contains(.shift)) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
