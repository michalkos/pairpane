import Foundation
import Testing
@testable import Pairpane

struct FileOperationQueueTests {
    let dir: TempDirectory
    let src: URL, dst: URL
    let fm = FileManager.default

    init() throws {
        dir = try TempDirectory()
        src = try dir.folder("src")
        dst = try dir.folder("dst")
    }

    private func contents(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private func names(_ folder: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// Resolver that records every conflict it's asked about and always answers `decision`.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [FileConflict] = []
        var conflicts: [FileConflict] { lock.withLock { asked } }
        func resolver(_ decision: ConflictDecision) -> ConflictResolver {
            { conflict in self.lock.withLock { self.asked.append(conflict) }; return decision }
        }
    }

    // MARK: Operations

    /// Queue whose copies count as cross-volume, so they copy bytes instead of cloning.
    private func crossVolumeQueue() -> FileOperationQueue { FileOperationQueue(isSameVolume: { _, _ in false }) }

    private static var tempVolumeClones: Bool {
        let key = URLResourceKey.volumeSupportsFileCloningKey
        return (try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [key]).volumeSupportsFileCloning) ?? false
    }

    @Test func crossVolumeCopyCopiesFilesAndFoldersWithByteProgress() async throws {
        let a = try dir.file("src/a.txt", contents: "hello")
        let folder = try dir.folder("src/sub")
        try dir.file("src/sub/b.txt", contents: "world!")

        let job = await crossVolumeQueue().enqueue(.copy([a, folder], into: dst))
        let result = try await job.result()
        var last = FileOperationProgress()
        for await progress in job.progress { last = progress }

        #expect(result.map(\.lastPathComponent) == ["a.txt", "sub"])
        #expect(contents(dst.appending(path: "sub/b.txt")) == "world!")
        #expect(contents(a) == "hello") // source kept
        #expect(last.completedItems == 2 && last.totalItems == 2)
        #expect(last.totalBytes == 11 && last.completedBytes == 11)
    }

    @Test(.enabled(if: tempVolumeClones, "temp volume doesn't support cloning"))
    func sameVolumeCopyClonesWithoutSizingOrByteProgress() async throws {
        let a = try dir.file("src/a.txt", contents: "hello")
        let folder = try dir.folder("src/sub")
        try dir.file("src/sub/b.txt", contents: "world!")

        let job = await FileOperationQueue().enqueue(.copy([a, folder], into: dst))
        #expect(try await job.result().map(\.lastPathComponent) == ["a.txt", "sub"])
        var last = FileOperationProgress()
        for await progress in job.progress { last = progress }

        #expect(contents(dst.appending(path: "sub/b.txt")) == "world!")
        #expect(last.completedItems == 2 && last.totalBytes == 0 && last.completedBytes == 0)
        for path in ["a.txt", "sub/b.txt"] {
            let values = try dst.appending(path: path).resourceValues(forKeys: [.mayShareFileContentKey])
            #expect(values.mayShareFileContent == true, "\(path) wasn't cloned")
        }
    }

    @Test func sameVolumeMoveRenamesWithoutCopyingData() async throws {
        let a = try dir.file("src/a.txt", contents: "x")
        let job = await FileOperationQueue().enqueue(.move([a], into: dst))
        #expect(try await job.result() == [dst.appending(path: "a.txt")])
        #expect(!fm.fileExists(atPath: a.path))
        #expect(contents(dst.appending(path: "a.txt")) == "x")
        var last = FileOperationProgress()
        for await progress in job.progress { last = progress }
        #expect(last.totalBytes == 0)
    }

    @Test func crossVolumeMoveCopiesThenDeletes() async throws {
        let folder = try dir.folder("src/sub")
        try dir.file("src/sub/b.txt", contents: "abc")
        let job = await crossVolumeQueue().enqueue(.move([folder], into: dst))
        _ = try await job.result()
        var last = FileOperationProgress()
        for await progress in job.progress { last = progress }

        #expect(!fm.fileExists(atPath: folder.path))
        #expect(contents(dst.appending(path: "sub/b.txt")) == "abc")
        #expect(last.completedBytes == 3)
    }

    @Test func renames() async throws {
        let a = try dir.file("src/a.txt")
        try dir.file("src/taken.txt")
        let queue = FileOperationQueue()

        let renamed = try await queue.enqueue(.rename(a, to: "b.txt")).result()
        #expect(renamed == [src.appending(path: "b.txt")])
        #expect(try names(src) == ["b.txt", "taken.txt"])

        await #expect(throws: FileOperationError.alreadyExists("taken.txt")) {
            try await queue.enqueue(.rename(renamed[0], to: "taken.txt")).result()
        }
        await #expect(throws: FileOperationError.invalidName("a/b")) {
            try await queue.enqueue(.rename(renamed[0], to: "a/b")).result()
        }
        // Case-only rename is allowed even on a case-insensitive volume.
        _ = try await queue.enqueue(.rename(renamed[0], to: "B.txt")).result()
        #expect(try names(src) == ["B.txt", "taken.txt"])
    }

    @Test func setsTagsAndUndoesThem() async throws {
        let a = try dir.file("src/a.txt")
        func tags() throws -> [String] { try a.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? [] }
        let queue = FileOperationQueue()
        let operation = FileOperation.setTags([TagChange(url: a, old: [], new: ["Red", "work"])])

        let changes = try await queue.enqueue(operation).changes()
        #expect(try tags() == ["Red", "work"])
        let undo = try #require(operation.undo(after: changes))
        _ = try await queue.enqueue(undo).result()
        #expect(try tags().isEmpty)
    }

    @Test func togglingAddsToItemsWithoutTheTagOrRemovesFromAll() {
        let a = URL(filePath: "/x/a"), b = URL(filePath: "/x/b")
        #expect(TagChange.toggling("Red", on: [(a, ["Red"]), (b, ["Blue"])]) == [TagChange(url: b, old: ["Blue"], new: ["Blue", "Red"])])
        #expect(TagChange.toggling("Red", on: [(a, ["Red"]), (b, ["Blue", "Red"])]) == [
            TagChange(url: a, old: ["Red"], new: []), TagChange(url: b, old: ["Blue", "Red"], new: ["Blue"]),
        ])
    }

    @Test func trashesThroughInjectedTrash() async throws {
        let a = try dir.file("src/a.txt")
        let trash = try dir.folder("Trash")
        let queue = FileOperationQueue(trashItem: { url in
            let target = trash.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
        #expect(try await queue.enqueue(.trash([a])).result() == [trash.appending(path: "a.txt")])
        #expect(try names(src).isEmpty)
    }

    @Test func deletesFilesAndNonEmptyFolders() async throws {
        let a = try dir.file("src/a.txt")
        let sub = try dir.folder("src/sub")
        _ = try dir.file("src/sub/inner/b.txt")
        _ = try dir.file("src/keep.txt")
        #expect(try await FileOperationQueue().enqueue(.delete([a, sub])).result().isEmpty)
        #expect(try names(src) == ["keep.txt"])
    }

    @Test func deleteReportsMissingItem() async throws {
        let missing = src.appending(path: "gone.txt")
        await #expect(throws: CocoaError.self) {
            try await FileOperationQueue().enqueue(.delete([missing])).result()
        }
    }

    @Test func newFolderPicksFreeName() async throws {
        let queue = FileOperationQueue()
        _ = try await queue.enqueue(.newFolder(in: dst)).result()
        let second = try await queue.enqueue(.newFolder(in: dst)).result()
        #expect(second.map(\.lastPathComponent) == ["untitled folder 2"])
        #expect(try names(dst) == ["untitled folder", "untitled folder 2"])
    }

    @Test func newFileIsEmptyAndPicksFreeName() async throws {
        let queue = FileOperationQueue()
        let first = try await queue.enqueue(.newFile(in: dst)).result()
        let second = try await queue.enqueue(.newFile(in: dst)).result()
        #expect(second.map(\.lastPathComponent) == ["untitled 2.txt"])
        #expect(try Data(contentsOf: first[0]).isEmpty)
    }

    // MARK: Undo

    @Test func undoOperations() {
        let a = URL(filePath: "/s/a"), b = URL(filePath: "/d/a"), c = URL(filePath: "/d/a 2")
        #expect(FileOperation.copy([a], into: b).undo(after: [FileMove(from: a, to: c)]) == .trash([c]))
        #expect(FileOperation.symlink([a], into: b).undo(after: [FileMove(from: a, to: c)]) == .trash([c]))
        #expect(FileOperation.newFolder(in: b).undo(after: [FileMove(from: c, to: c)]) == .trash([c]))
        #expect(FileOperation.newFile(in: b).undo(after: [FileMove(from: c, to: c)]) == .trash([c]))
        #expect(FileOperation.extract([a]).undo(after: [FileMove(from: c, to: c)]) == .trash([c]))
        #expect(FileOperation.compress([a], password: "x").undo(after: [FileMove(from: c, to: c)]) == .trash([c]))
        #expect(FileOperation.move([a], into: b).undo(after: [FileMove(from: a, to: c)]) == .restore([FileMove(from: c, to: a)]))
        #expect(FileOperation.trash([a]).undo(after: [FileMove(from: a, to: c)]) == .restore([FileMove(from: c, to: a)]))
        #expect(FileOperation.restore([FileMove(from: c, to: a)]).undo(after: [FileMove(from: c, to: a)]) == .restore([FileMove(from: a, to: c)]))
        // Nothing happened (all skipped, same-name rename) or can't be undone.
        #expect(FileOperation.copy([a], into: b).undo(after: []) == nil)
        #expect(FileOperation.rename(a, to: "a").undo(after: [FileMove(from: a, to: a)]) == nil)
        #expect(FileOperation.delete([a]).undo(after: []) == nil)
    }

    @Test func undoingTrashPutsItemsBack() async throws {
        let a = try dir.file("src/a.txt", contents: "x")
        let trash = try dir.folder("Trash")
        let queue = FileOperationQueue(trashItem: { url in
            let target = trash.appending(path: "a 12.00.00.txt")
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
        let operation = FileOperation.trash([a])
        let changes = try await queue.enqueue(operation).changes()
        let undo = try #require(operation.undo(after: changes))
        #expect(try await queue.enqueue(undo).result() == [a])
        #expect(contents(a) == "x")
        #expect(try names(trash).isEmpty)
    }

    @Test func restoreRefusesTakenDestination() async throws {
        let a = try dir.file("src/a.txt"), b = try dir.file("dst/a.txt")
        await #expect(throws: FileOperationError.alreadyExists("a.txt")) {
            try await FileOperationQueue().enqueue(.restore([FileMove(from: b, to: a)])).result()
        }
        #expect(fm.fileExists(atPath: b.path))
    }

    @Test func jobsRunInSubmissionOrder() async throws {
        let a = try dir.file("src/a.txt", contents: "x")
        let queue = FileOperationQueue()
        let copy = await queue.enqueue(.copy([a], into: dst))
        // Only succeeds if the copy already ran.
        let rename = await queue.enqueue(.rename(dst.appending(path: "a.txt"), to: "b.txt"))
        _ = try await (copy.result(), rename.result())
        #expect(try names(dst) == ["b.txt"])
    }

    @Test func refusesToCopyFolderIntoItself() async throws {
        let folder = try dir.folder("src/sub")
        let inner = try dir.folder("src/sub/inner")
        let queue = FileOperationQueue()
        await #expect(throws: FileOperationError.destinationInsideSource(folder)) {
            try await queue.enqueue(.copy([folder], into: inner)).result()
        }
        await #expect(throws: FileOperationError.destinationInsideSource(folder)) {
            try await queue.enqueue(.move([folder], into: folder)).result()
        }
    }

    @Test func copyIntoOwnFolderDuplicatesWithoutAsking() async throws {
        let a = try dir.file("src/a.txt")
        let recorder = Recorder()
        let result = try await FileOperationQueue()
            .enqueue(.copy([a], into: src), resolveConflict: recorder.resolver(.init(resolution: .stop)))
            .result()
        #expect(result.map(\.lastPathComponent) == ["a 2.txt"])
        #expect(recorder.conflicts.isEmpty)
    }

    /// The same item reached via another path isn't a conflict: "Replace" would delete the source itself.
    @Test(arguments: ["folder", "aliased", "case"], ["copy", "move", "symlink"])
    func itemsAlreadyInTheFolderAreNeverReplaced(path: String, kind: String) async throws {
        let sub = try dir.folder("src/sub")
        try dir.file("src/sub/a.txt", contents: "keep")
        let source: URL
        switch path {
        case "folder": source = sub // with a trailing slash, as listings give it
        case "aliased":
            let alias = dir.url.appending(path: "alias")
            try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: src.path)
            source = alias.appending(path: "sub")
        default:
            source = dir.url.appending(path: "SRC/sub")
            guard fm.fileExists(atPath: source.path) else { return } // case-sensitive volume
        }
        let operation: FileOperation = switch kind {
        case "copy": .copy([source], into: src)
        case "move": .move([source], into: src)
        default: .symlink([source], into: src)
        }
        let recorder = Recorder()
        let result = try await FileOperationQueue()
            .enqueue(operation, resolveConflict: recorder.resolver(.init(resolution: .replace)))
            .result()
        #expect(recorder.conflicts.isEmpty)
        #expect(result.map(\.lastPathComponent) == (kind == "move" ? [] : ["sub 2"]))
        #expect(contents(sub.appending(path: "a.txt")) == "keep")
    }

    @Test func hardLinkInAnotherFolderIsAnOrdinaryConflict() async throws {
        let a = try dir.file("src/a.txt", contents: "x")
        try fm.linkItem(at: a, to: dst.appending(path: "a.txt"))
        let recorder = Recorder()
        _ = try await FileOperationQueue()
            .enqueue(.copy([a], into: dst), resolveConflict: recorder.resolver(.init(resolution: .replace)))
            .result()
        #expect(recorder.conflicts.count == 1)
        #expect(contents(a) == "x" && contents(dst.appending(path: "a.txt")) == "x")
    }

    @Test func containmentIsRecognizedThroughAliasedPaths() async throws {
        let inner = try dir.file("dst/x/x", contents: "keep")
        let alias = dir.url.appending(path: "alias")
        try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: dst.path)
        let replace = Recorder().resolver(.init(resolution: .replace))
        await #expect(throws: FileOperationError.replaceWouldDeleteSource(dst.appending(path: "x"))) {
            try await FileOperationQueue().enqueue(.move([alias.appending(path: "x/x")], into: dst), resolveConflict: replace).result()
        }
        let folder = dst.appending(path: "x")
        await #expect(throws: FileOperationError.destinationInsideSource(folder)) {
            try await FileOperationQueue().enqueue(.copy([folder], into: alias.appending(path: "x"))).result()
        }
        #expect(contents(inner) == "keep")
    }

    // MARK: Symlinks

    private func linkTarget(_ url: URL) throws -> String {
        try fm.destinationOfSymbolicLink(atPath: url.path)
    }

    @Test func symlinksFilesAndFoldersKeepingSources() async throws {
        let a = try dir.file("src/a.txt", contents: "hello"), folder = try dir.folder("src/sub")
        let result = try await crossVolumeQueue().enqueue(.symlink([a, folder], into: dst)).result()
        #expect(result.map(\.lastPathComponent) == ["a.txt", "sub"])
        #expect(try result.map(linkTarget) == [a.path, folder.path])
        #expect(try names(src) == ["a.txt", "sub"])
    }

    @Test func symlinkIntoOwnFolderOrIntoTheLinkedFolder() async throws {
        let a = try dir.file("src/a.txt")
        let recorder = Recorder()
        let result = try await FileOperationQueue()
            .enqueue(.symlink([a, src], into: src), resolveConflict: recorder.resolver(.init(resolution: .stop)))
            .result()
        #expect(result.map(\.lastPathComponent) == ["a 2.txt", "src"])
        #expect(try result.map(linkTarget) == [a.path, src.path])
        #expect(recorder.conflicts.isEmpty)
    }

    @Test(arguments: [
        (ConflictDecision.Resolution.replace, ["a.txt"], String?.some("a.txt")),
        (.keepBoth, ["a 2.txt", "a.txt"], "a 2.txt"),
        (.skip, ["a.txt"], String?.none),
    ])
    func symlinkConflictResolution(resolution: ConflictDecision.Resolution, expectedNames: [String], link: String?) async throws {
        let a = try dir.file("src/a.txt", contents: "new")
        try dir.file("dst/a.txt", contents: "old")
        let result = try await FileOperationQueue()
            .enqueue(.symlink([a], into: dst), resolveConflict: Recorder().resolver(.init(resolution: resolution)))
            .result()
        #expect(try names(dst) == expectedNames)
        #expect(result.map(\.lastPathComponent) == (link.map { [$0] } ?? []))
        #expect(try result.map(linkTarget) == result.map { _ in a.path })
        #expect(contents(a) == "new")
    }

    @Test func symlinkToMissingItemFailsWithoutReplacing() async throws {
        try dir.file("dst/gone.txt", contents: "keep")
        let job = await FileOperationQueue().enqueue(
            .symlink([src.appending(path: "gone.txt")], into: dst),
            resolveConflict: Recorder().resolver(.init(resolution: .replace))
        )
        await #expect(throws: CocoaError.self) { try await job.result() }
        #expect(contents(dst.appending(path: "gone.txt")) == "keep")
    }

    // MARK: Conflicts

    @Test(arguments: [
        (ConflictDecision.Resolution.replace, ["a.txt"], "new"),
        (.keepBoth, ["a 2.txt", "a.txt"], "old"),
        (.skip, ["a.txt"], "old"),
    ])
    func conflictResolution(resolution: ConflictDecision.Resolution, expectedNames: [String], existing: String) async throws {
        let a = try dir.file("src/a.txt", contents: "new")
        try dir.file("dst/a.txt", contents: "old")
        let recorder = Recorder()
        _ = try await FileOperationQueue()
            .enqueue(.copy([a], into: dst), resolveConflict: recorder.resolver(.init(resolution: resolution)))
            .result()
        #expect(recorder.conflicts == [FileConflict(source: a, destination: dst.appending(path: "a.txt"))])
        #expect(try names(dst) == expectedNames)
        #expect(contents(dst.appending(path: "a.txt")) == existing)
    }

    @Test func replaceNeverDeletesFolderContainingSource() async throws {
        let inner = try dir.file("dst/x/x", contents: "keep")
        let job = await FileOperationQueue()
            .enqueue(.move([inner], into: dst), resolveConflict: Recorder().resolver(.init(resolution: .replace)))
        await #expect(throws: FileOperationError.replaceWouldDeleteSource(dst.appending(path: "x"))) {
            try await job.result()
        }
        #expect(contents(inner) == "keep")
    }

    /// The source disappears while the conflict sheet is up: the existing item stays, with nothing left beside it.
    @Test(arguments: ["copy", "move", "symlink"], [true, false])
    func failedReplaceKeepsExistingItem(kind: String, sameVolume: Bool) async throws {
        let a = try dir.file("src/a.txt", contents: "new")
        try dir.file("dst/a.txt", contents: "old")
        let operation: FileOperation = switch kind {
        case "copy": .copy([a], into: dst)
        case "move": .move([a], into: dst)
        default: .symlink([a], into: dst)
        }
        let job = await FileOperationQueue(isSameVolume: { _, _ in sameVolume }).enqueue(operation) { _ in
            try? FileManager.default.removeItem(at: a)
            return ConflictDecision(resolution: .replace)
        }
        await #expect(throws: (any Error).self) { try await job.result() }
        #expect(try names(dst) == ["a.txt"])
        #expect(contents(dst.appending(path: "a.txt")) == "old")
    }

    @Test(arguments: [true, false])
    func moveReplacesFolder(sameVolume: Bool) async throws {
        try dir.file("src/x/new.txt")
        try dir.file("dst/x/old.txt")
        _ = try await FileOperationQueue(isSameVolume: { _, _ in sameVolume })
            .enqueue(.move([src.appending(path: "x")], into: dst), resolveConflict: Recorder().resolver(.init(resolution: .replace)))
            .result()
        #expect(try names(src).isEmpty)
        #expect(try names(dst) == ["x"])
        #expect(try names(dst.appending(path: "x")) == ["new.txt"])
    }

    @Test func stopAbortsRemainingItems() async throws {
        let a = try dir.file("src/a.txt", contents: "new")
        let b = try dir.file("src/b.txt")
        try dir.file("dst/a.txt", contents: "old")
        let job = await FileOperationQueue()
            .enqueue(.copy([a, b], into: dst), resolveConflict: Recorder().resolver(.init(resolution: .stop)))
        await #expect(throws: CancellationError.self) { try await job.result() }
        #expect(try names(dst) == ["a.txt"])
        #expect(contents(dst.appending(path: "a.txt")) == "old")
    }

    /// Items done before "Stop" or an error are reported, so they can be undone.
    @Test func partialOutcomeKeepsCompletedItems() async throws {
        let a = try dir.file("src/a.txt"), b = try dir.file("src/b.txt")
        try dir.file("dst/b.txt")
        let link = FileOperation.symlink([a, b], into: dst)
        let stopped = await FileOperationQueue()
            .enqueue(link, resolveConflict: Recorder().resolver(.init(resolution: .stop))).outcome()
        #expect(stopped.error is CancellationError)
        #expect(stopped.changes == [FileMove(from: a, to: dst.appending(path: "a.txt"))])
        #expect(link.undo(after: stopped.changes) == .trash([dst.appending(path: "a.txt")]))

        let gone = src.appending(path: "gone.txt")
        let tag = FileOperation.setTags([a, gone, b].map { TagChange(url: $0, old: [], new: ["Red"]) })
        let failed = await FileOperationQueue().enqueue(tag).outcome()
        #expect(failed.error != nil)
        #expect(tag.undo(after: failed.changes) == .setTags([TagChange(url: a, old: ["Red"], new: [])]))
        #expect(tag.undo(after: []) == nil)
    }

    @Test func applyToAllAsksOnce() async throws {
        let sources = try ["a.txt", "b.txt", "c.txt"].map { try dir.file("src/\($0)", contents: "new") }
        try dir.file("dst/a.txt", contents: "old")
        try dir.file("dst/b.txt", contents: "old")
        let recorder = Recorder()
        _ = try await FileOperationQueue()
            .enqueue(.copy(sources, into: dst), resolveConflict: recorder.resolver(.init(resolution: .skip, applyToAll: true)))
            .result()
        #expect(recorder.conflicts.count == 1)
        #expect(contents(dst.appending(path: "b.txt")) == "old")
        #expect(contents(dst.appending(path: "c.txt")) == "new")
    }

    // MARK: Cancellation

    @Test func cancelMidCopyRemovesPartialDestination() async throws {
        let big = src.appending(path: "big.bin")
        try Data(count: 256 << 20).write(to: big) // 256 MB of zeros, copied in many chunks
        let job = await crossVolumeQueue().enqueue(.copy([big], into: dst))

        for await progress in job.progress where progress.completedBytes > 0 {
            job.cancel()
            break
        }
        await #expect(throws: CancellationError.self) { try await job.result() }
        #expect(try names(dst).isEmpty)
        #expect(fm.fileExists(atPath: big.path))
    }

    @Test func cancelWhileQueuedNeverStarts() async throws {
        let a = try dir.file("src/a.txt")
        let queue = FileOperationQueue()
        let first = await queue.enqueue(.newFolder(in: dst))
        let second = await queue.enqueue(.copy([a], into: dst))
        second.cancel()
        _ = try await first.result()
        await #expect(throws: CancellationError.self) { try await second.result() }
        #expect(try names(dst) == ["untitled folder"])
    }

    // MARK: Keep Both naming

    @Test(arguments: [
        ("file.txt", true, ["file.txt"], "file 2.txt"),
        ("file.txt", true, ["file.txt", "file 2.txt"], "file 3.txt"),
        ("file 2.txt", true, ["file 2.txt"], "file 3.txt"),
        ("Makefile", true, ["Makefile"], "Makefile 2"),
        ("archive.tar.gz", true, ["archive.tar.gz"], "archive.tar 2.gz"),
        ("v1.2", false, ["v1.2"], "v1.2 2"),
        ("free.txt", true, [], "free.txt"),
    ])
    func keepBothName(name: String, splitExtension: Bool, taken: [String], expected: String) {
        #expect(FileOperationRunner.keepBothName(for: name, splitExtension: splitExtension, isTaken: Set(taken).contains) == expected)
    }
}
