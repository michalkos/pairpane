import Foundation
import Testing
@testable import Pairpane

struct FileContextMenuTests {
    private static func item(_ name: String, folder: Bool = false, package: Bool = false) -> FileItem {
        FileItem(
            url: URL(filePath: "/x/\(name)"), name: name, isDirectory: folder || package,
            isPackage: package, size: nil, modificationDate: nil, isHidden: false, kind: ""
        )
    }

    @Test func emptySpaceShowsFolderActions() {
        #expect(FileContextMenu.entries(for: [], isDual: true) == [.newFolder, .newFile, .separator, .getInfo, .separator, .paste, .pasteByMoving, .pasteAsSymlink, .separator, .refresh])
    }

    @Test func filesGetNoFolderOnlyEntries() {
        // A package is a file here.
        #expect(FileContextMenu.entries(for: [Self.item("a.txt"), Self.item("X.app", package: true)], isDual: false) == [
            .open, .openWith, .quickLook, .separator, .getInfo, .rename, .compress, .compressWithPassword, .separator, .copy, .copyPath, .share,
            .separator, .tags, .separator, .moveToTrash, .deleteImmediately,
        ])
    }

    @Test func folderInSelectionAddsOtherPaneNewTabAndGroupEntries() {
        #expect(FileContextMenu.entries(for: [Self.item("a.txt"), Self.item("sub", folder: true)], isDual: true) == [
            .open, .openInOtherPane, .openInNewTab, .quickLook, .separator, .getInfo, .rename, .compress, .compressWithPassword, .separator,
            .copy, .copyPath, .share, .copyToOtherPane, .moveToOtherPane, .separator, .tags, .addToGroup, .separator, .moveToTrash, .deleteImmediately,
        ])
    }

    @Test func singleLayoutHidesOtherPaneTransfers() {
        #expect(FileContextMenu.entries(for: [Self.item("sub", folder: true)], isDual: false) == [
            .open, .openInOtherPane, .openInNewTab, .quickLook, .separator, .getInfo, .rename, .compress, .compressWithPassword, .separator,
            .copy, .copyPath, .share, .separator, .tags, .addToGroup, .separator, .moveToTrash, .deleteImmediately,
        ])
    }

    @Test func extractIsForArchivesOnly() {
        #expect(FileContextMenu.entries(for: [Self.item("a.zip"), Self.item("b.tar.gz")], isDual: false).contains(.extract))
        #expect(!FileContextMenu.canExtract([Self.item("a.zip"), Self.item("b.txt")]))
        #expect(!FileContextMenu.canExtract([Self.item("folder.zip", folder: true)]))
        #expect(!FileContextMenu.canExtract([]))
    }

    @Test func virtualFolderAddsShowInEnclosingFolder() {
        let entries = FileContextMenu.entries(for: [Self.item("a.txt")], isDual: false, isVirtual: true)
        #expect(entries.prefix(4) == [.open, .openWith, .showInEnclosingFolder, .quickLook])
        #expect(!FileContextMenu.entries(for: [], isDual: false, isVirtual: true).contains(.showInEnclosingFolder))
    }

    @Test(arguments: [
        (2, IndexSet([1, 2, 3]), IndexSet([1, 2, 3])), // inside the selection: kept
        (5, IndexSet([1, 2, 3]), IndexSet([5])), // another row: just that row
        (0, IndexSet(), IndexSet([0])),
        (-1, IndexSet([1, 2]), IndexSet()), // empty space: cleared
    ])
    func rightClickAdjustsSelection(row: Int, selected: IndexSet, expected: IndexSet) {
        #expect(FileContextMenu.selection(afterClickOn: row, in: selected) == expected)
    }
}
