import Foundation
import Testing
@testable import Pairpane

@MainActor
struct AppSettingsTests {
    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "PairpaneTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func freshDefaults() throws {
        try Self.withDefaults { defaults in
            let settings = AppSettings(defaults: defaults)
            #expect(settings.summonMode == .summonToCurrentSpace)
            #expect(!settings.showHiddenFiles)
            #expect(settings.extractsArchivesOnOpen)
            #expect(settings.hiddenSidebarSections.isEmpty)
            #expect(settings.sidebarSectionOrder == SidebarSection.ID.builtIn)
            #expect(settings.appURLs[.terminal]?.lastPathComponent == "Terminal.app")
            #expect(settings.appURLs[.editor] == nil)
            #expect(settings.fileListColumns == FileListColumns())
        }
    }

    /// A new instance on the same defaults stands in for a relaunch.
    @Test func changesPersistAcrossInstances() throws {
        try Self.withDefaults { defaults in
            let settings = AppSettings(defaults: defaults)
            settings.summonMode = .switchToWindowSpace
            settings.showHiddenFiles = true
            settings.extractsArchivesOnOpen = false
            settings.hiddenSidebarSections = [.tags, .recents]
            settings.sidebarSectionOrder = [.favorites, .devices, .tags, .recents]
            settings.fileListColumns.setShown(true, for: .tags)
            settings.fileListColumns.setShown(false, for: .kind)
            settings.fileListColumns.setWidth(321, for: .size)
            settings.fileListColumns.reorder([.name, .tags, .size, .dateModified])

            let relaunched = AppSettings(defaults: defaults)
            #expect(relaunched.summonMode == .switchToWindowSpace)
            #expect(SummonMode.current(in: defaults) == .switchToWindowSpace)
            #expect(relaunched.showHiddenFiles)
            #expect(!relaunched.extractsArchivesOnOpen)
            #expect(relaunched.hiddenSidebarSections == [.tags, .recents])
            #expect(relaunched.sidebarSectionOrder == [.favorites, .devices, .tags, .recents])
            #expect(relaunched.fileListColumns == settings.fileListColumns)
            #expect(relaunched.fileListColumns.shown == [.name, .tags, .size, .dateModified])
            #expect(relaunched.fileListColumns != FileListColumns())
        }
    }

    @Test func choosingAndResettingApps() throws {
        try Self.withDefaults { defaults in
            let settings = AppSettings(defaults: defaults)
            let finder = URL(filePath: "/System/Library/CoreServices/Finder.app")
            #expect(settings.choose(finder, for: .editor))
            #expect(settings.appURLs[.editor]?.lastPathComponent == "Finder.app")
            #expect(ExternalApp.editor.menuTitle(in: defaults) == "Open in Finder")
            #expect(settings.choose(finder, for: .terminal))

            settings.resetApp(.editor)
            settings.resetApp(.terminal)
            #expect(settings.appURLs[.editor] == nil)
            #expect(settings.appURLs[.terminal]?.lastPathComponent == "Terminal.app")
        }
    }

    @Test func savedSectionOrderIsNormalized() {
        let group = SidebarSection.ID.group(UUID())
        #expect(AppSettings.normalizedSectionOrder([]) == SidebarSection.ID.builtIn)
        #expect(AppSettings.normalizedSectionOrder([.tags, group, .tags, .devices]) == [.tags, .devices, .recents, .favorites])
    }

    @Test func movingSidebarSections() throws {
        try Self.withDefaults { defaults in
            let settings = AppSettings(defaults: defaults)  // devices, recents, tags, favorites
            settings.moveSidebarSection(.devices, to: .tags)
            #expect(settings.sidebarSectionOrder == [.recents, .tags, .devices, .favorites])
            settings.moveSidebarSection(.favorites, to: .recents)
            #expect(settings.sidebarSectionOrder == [.favorites, .recents, .tags, .devices])
            settings.moveSidebarSection(.devices, by: -1)
            #expect(settings.sidebarSectionOrder == [.favorites, .recents, .devices, .tags])
            settings.moveSidebarSection(.favorites, by: -1)  // already first
            #expect(settings.sidebarSectionOrder == [.favorites, .recents, .devices, .tags])
        }
    }
}
