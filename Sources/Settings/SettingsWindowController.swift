import AppKit
import SwiftUI

/// The Settings window (app menu ▸ Settings…, ⌘,): one reusable window with native toolbar-style
/// tabs (General, Sidebar, Columns, Default Viewer), each hosting a SwiftUI `Form` from `SettingsView`.
/// Closing only hides it. Separate from the main window, which stays the app's only browser window.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let fileViewer = DefaultFileViewer()
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        for tab in SettingsView.Tab.allCases {
            let content = NSHostingController(rootView: SettingsView(tab: tab, settings: .shared, fileViewer: fileViewer))
            content.title = tab.title
            content.sizingOptions = .preferredContentSize
            let item = NSTabViewItem(viewController: content)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// One Settings tab's content as a grouped `Form`. Every control writes `AppSettings` directly,
/// which persists and applies it immediately; Default Viewer changes system settings through
/// `DefaultFileViewer`.
struct SettingsView: View {
    let tab: Tab
    @Bindable var settings: AppSettings
    let fileViewer: DefaultFileViewer

    enum Tab: CaseIterable {
        case general, sidebar, columns, defaultViewer

        var title: String {
            switch self {
            case .general: "General"
            case .sidebar: "Sidebar"
            case .columns: "Columns"
            case .defaultViewer: "Default Viewer"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .sidebar: "sidebar.left"
            case .columns: "tablecells"
            case .defaultViewer: "folder"
            }
        }

        /// Fixed content height; the window resizes to it when switching tabs.
        var height: CGFloat {
            switch self {
            case .general: 455
            case .sidebar: 360
            case .columns: 470
            case .defaultViewer: 225
            }
        }
    }

    var body: some View {
        Group {
            switch tab {
            case .general: general
            case .sidebar: sidebar
            case .columns: columns
            case .defaultViewer: defaultViewer
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: tab.height)
    }

    private var general: some View {
        Form {
            Picker("When the window is on another Space", selection: $settings.summonMode) {
                Text("Bring it to the current Space").tag(SummonMode.summonToCurrentSpace)
                Text("Switch to its Space").tag(SummonMode.switchToWindowSpace)
            }
            .pickerStyle(.radioGroup)
            Toggle(isOn: $settings.showHiddenFiles) {
                Text("Show hidden files")
                Text("Applies to both panes now; ⇧⌘. toggles a single pane.")
            }
            Toggle(isOn: $settings.extractsArchivesOnOpen) {
                Text("Extract archives when opening them")
                Text("Instead of Archive Utility. Archives set to open in another app still do.")
            }
            Section("Open in") {
                appRow("Terminal", .terminal)
                appRow("Editor", .editor)
            }
            Section {
                LabeledContent("Command-line tool") {
                    Button("Install Command-Line Tool…") { Task { await CommandLineTool.installShowingResult() } }
                }
            } footer: {
                Text("Links “pairpane” into /usr/local/bin, or ~/.local/bin if that isn’t writable. “pairpane” opens the current folder, “pairpane <path>” opens a folder or reveals a file.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sidebar: some View {
        Form {
            Section {
                ForEach(settings.sidebarSectionOrder, id: \.self) { id in
                    Toggle(isOn: Binding(
                        get: { !settings.hiddenSidebarSections.contains(id) },
                        set: { shown in
                            if shown { settings.hiddenSidebarSections.remove(id) } else { settings.hiddenSidebarSections.insert(id) }
                        }
                    )) {
                        Label(Self.title(of: id), systemImage: "line.3.horizontal")
                    }
                    // `onMove` doesn't reorder inside a grouped Form on macOS, so rows drag their
                    // section key and drop onto each other; the context menu is the fallback.
                    .draggable(Self.dragKey(of: id))
                    .dropDestination(for: String.self) { keys, _ in
                        guard let dragged = settings.sidebarSectionOrder.first(where: { Self.dragKey(of: $0) == keys.first }) else { return false }
                        withAnimation { settings.moveSidebarSection(dragged, to: id) }
                        return true
                    }
                    .contextMenu {
                        Button("Move Up") { withAnimation { settings.moveSidebarSection(id, by: -1) } }
                            .disabled(settings.sidebarSectionOrder.first == id)
                        Button("Move Down") { withAnimation { settings.moveSidebarSection(id, by: 1) } }
                            .disabled(settings.sidebarSectionOrder.last == id)
                    }
                }
            } header: {
                Text("Show in Sidebar")
            } footer: {
                Text("Drag a row onto another to reorder, or right-click it. Custom groups follow these sections.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: $settings.showsTrashInSidebar) {
                    Text("Show Trash in Favorites")
                    Text("Pairpane needs Full Disk Access to list the Trash. Go ▸ Trash works either way.")
                }
            }
        }
    }

    /// The same checklist as the file list header's context menu; Name is always shown.
    private var columns: some View {
        Form {
            Section {
                ForEach(FileColumn.allCases, id: \.self) { column in
                    Toggle(column.title, isOn: Binding(
                        get: { settings.fileListColumns.isShown(column) },
                        set: { settings.fileListColumns.setShown($0, for: column) }
                    ))
                    .disabled(column == .name)
                }
            } header: {
                Text("Show in File List")
            } footer: {
                Text("Applies to both panes. Right-click a column header for this list; drag headers to reorder columns and their edges to resize them.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Calculate all sizes", isOn: $settings.calculatesFolderSizes)
            } footer: {
                Text("Shows folder and package sizes in the Size column, measured in the background. Also in the View menu. Refresh measures them again.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var defaultViewer: some View {
        Form {
            Section {
                LabeledContent("“Show in Finder” in other apps", value: fileViewer.revealAppName)
                LabeledContent("Opening folders", value: fileViewer.folderAppName)
                HStack {
                    Button("Set Pairpane as Default") { fileViewer.makeDefault(true) }
                        .disabled(fileViewer.revealsHere)
                    Button("Restore Finder") { fileViewer.makeDefault(false) }
                        .disabled(fileViewer.fileViewerID == nil)
                }
            } footer: {
                Text("Apps that are already open may keep revealing in Finder until you quit and reopen them, or log out and back in. macOS doesn’t let apps change which app opens folders, so Dock stacks and folders opened from other apps still open in Finder. Finder’s own windows, the Desktop and Open/Save dialogs always stay Finder. Restore Finder before deleting Pairpane.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { fileViewer.refresh() }
    }

    /// The chosen app with its icon (or "Ask on first use"), plus Choose… and Reset. The status
    /// never truncates, so both rows keep their buttons aligned at the trailing edge.
    private func appRow(_ title: String, _ app: ExternalApp) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                if let url = settings.appURLs[app] {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 16, height: 16)
                    Text(url.deletingPathExtension().lastPathComponent)
                        .fixedSize()
                } else {
                    Text("Ask on first use")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Button("Choose…") {
                    let panel = ExternalApp.pickerPanel()
                    if panel.runModal() == .OK, let url = panel.url { settings.choose(url, for: app) }
                }
                Button("Reset") { settings.resetApp(app) }
                    .disabled(settings.appURLs[app] == nil)
            }
        }
    }

    /// Drag payload naming a built-in section ("devices", "tags", …).
    private static func dragKey(of id: SidebarSection.ID) -> String { String(describing: id) }

    private static func title(of id: SidebarSection.ID) -> String {
        switch id {
        case .devices: "Devices"
        case .recents: "Recent Folders"
        case .tags: "Tags"
        case .favorites: "Favorites"
        case .group: "Group"
        }
    }
}
