import AppKit
import Observation

/// The preferences edited in the Settings window. Settings, not session state: every change is
/// written to UserDefaults right away, and the app picks it up live. `WindowSummoner` and
/// `ExternalApp` read their keys on every use; the window controller observes the rest.
@Observable @MainActor
final class AppSettings {
    static let shared = AppSettings()

    private enum Keys {
        static let showHiddenFiles = "showHiddenFiles"
        static let hiddenSidebarSections = "hiddenSidebarSections"
        static let sidebarSectionOrder = "sidebarSectionOrder"
        static let fileListColumns = "fileListColumns"
        static let calculatesFolderSizes = "calculateAllSizes"
        static let showsTrashInSidebar = "showsTrashInSidebar"
        static let extractsArchivesOnOpen = "extractsArchivesOnOpen"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// How the main window comes forward from another Space.
    var summonMode: SummonMode {
        didSet { defaults.set(summonMode.rawValue, forKey: SummonMode.defaultsKey) }
    }

    /// Hidden files in panes without saved state; changing it also applies it to both panes
    /// (⇧⌘. still toggles a single pane).
    var showHiddenFiles: Bool {
        didSet { defaults.set(showHiddenFiles, forKey: Keys.showHiddenFiles) }
    }

    /// Built-in sidebar sections turned off (custom groups are deleted instead);
    /// `SidebarStore.hiddenSections` mirrors it.
    var hiddenSidebarSections: Set<SidebarSection.ID> {
        didSet { defaults.set(try? JSONEncoder().encode(hiddenSidebarSections), forKey: Keys.hiddenSidebarSections) }
    }

    /// Order of the built-in sidebar sections, always each of `SidebarSection.ID.builtIn` exactly
    /// once; `SidebarStore.sectionOrder` mirrors it.
    var sidebarSectionOrder: [SidebarSection.ID] {
        didSet { defaults.set(try? JSONEncoder().encode(sidebarSectionOrder), forKey: Keys.sidebarSectionOrder) }
    }

    /// File list columns (shown, order, widths) of both panes: edited from the list header (right-click,
    /// dragging, resizing) and Settings ▸ Columns.
    var fileListColumns: FileListColumns {
        didSet { defaults.set(try? JSONEncoder().encode(fileListColumns), forKey: Keys.fileListColumns) }
    }

    /// Calculate All Sizes: panes measure their folders in the background for the Size column.
    var calculatesFolderSizes: Bool {
        didSet { defaults.set(calculatesFolderSizes, forKey: Keys.calculatesFolderSizes) }
    }

    /// The Trash row in Favorites (off by default: listing the Trash needs Full Disk Access);
    /// `SidebarStore.showsTrash` mirrors it.
    var showsTrashInSidebar: Bool {
        didSet { defaults.set(showsTrashInSidebar, forKey: Keys.showsTrashInSidebar) }
    }

    /// Opening an archive extracts it in Pairpane instead of Archive Utility (on by default). Archives with
    /// another default app still open in that; see `FileBrowser.openSelection`.
    var extractsArchivesOnOpen: Bool {
        didSet { defaults.set(extractsArchivesOnOpen, forKey: Keys.extractsArchivesOnOpen) }
    }

    /// The apps behind Open in Terminal / Editor as `ExternalApp.appURL` resolves them (no editor = none chosen).
    private(set) var appURLs: [ExternalApp: URL] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        summonMode = SummonMode.current(in: defaults)
        showHiddenFiles = defaults.bool(forKey: Keys.showHiddenFiles)
        hiddenSidebarSections = defaults.data(forKey: Keys.hiddenSidebarSections)
            .flatMap { try? JSONDecoder().decode(Set<SidebarSection.ID>.self, from: $0) } ?? []
        sidebarSectionOrder = Self.normalizedSectionOrder(
            defaults.data(forKey: Keys.sidebarSectionOrder)
                .flatMap { try? JSONDecoder().decode([SidebarSection.ID].self, from: $0) } ?? []
        )
        fileListColumns = defaults.data(forKey: Keys.fileListColumns)
            .flatMap { try? JSONDecoder().decode(FileListColumns.self, from: $0) } ?? FileListColumns()
        calculatesFolderSizes = defaults.bool(forKey: Keys.calculatesFolderSizes)
        showsTrashInSidebar = defaults.bool(forKey: Keys.showsTrashInSidebar)
        extractsArchivesOnOpen = defaults.object(forKey: Keys.extractsArchivesOnOpen) as? Bool ?? true
        refreshAppURLs()
    }

    /// Remembers `appURL` for `app` (see `ExternalApp.choose`); false if it isn't an app bundle.
    @discardableResult
    func choose(_ appURL: URL, for app: ExternalApp) -> Bool {
        defer { refreshAppURLs() }
        return app.choose(appURL, in: defaults)
    }

    /// Forgets the choice: back to Terminal for the terminal, to "ask on first use" for the editor.
    func resetApp(_ app: ExternalApp) {
        defaults.removeObject(forKey: app.defaultsKey)
        refreshAppURLs()
    }

    /// Puts built-in section `id` where `target` is (dropping it onto that row); the rows between
    /// shift by one. No-op if either isn't in the order.
    func moveSidebarSection(_ id: SidebarSection.ID, to target: SidebarSection.ID) {
        guard id != target, let from = sidebarSectionOrder.firstIndex(of: id),
              let to = sidebarSectionOrder.firstIndex(of: target) else { return }
        var order = sidebarSectionOrder
        order.remove(at: from)
        order.insert(id, at: to)
        sidebarSectionOrder = order
    }

    /// Swaps section `id` with its neighbor `offset` rows away (-1 up, 1 down), if there is one.
    func moveSidebarSection(_ id: SidebarSection.ID, by offset: Int) {
        guard let index = sidebarSectionOrder.firstIndex(of: id),
              sidebarSectionOrder.indices.contains(index + offset) else { return }
        moveSidebarSection(id, to: sidebarSectionOrder[index + offset])
    }

    /// A saved order made valid: unknown and duplicate entries dropped, missing built-in sections
    /// (e.g. ones added in a later version) appended in their default order.
    static func normalizedSectionOrder(_ saved: [SidebarSection.ID]) -> [SidebarSection.ID] {
        var order: [SidebarSection.ID] = []
        for id in saved + SidebarSection.ID.builtIn where SidebarSection.ID.builtIn.contains(id) && !order.contains(id) {
            order.append(id)
        }
        return order
    }

    private func refreshAppURLs() {
        appURLs = Dictionary(uniqueKeysWithValues: [ExternalApp.terminal, .editor].compactMap { app in
            app.appURL(in: defaults).map { (app, $0) }
        })
    }
}
