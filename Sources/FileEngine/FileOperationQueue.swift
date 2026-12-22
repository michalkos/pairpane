import Darwin
import Foundation

/// A file operation the queue can run.
enum FileOperation: Sendable, Equatable {
    case copy([URL], into: URL)
    case move([URL], into: URL)
    /// Creates a symbolic link (absolute path) to each item in `into`; name conflicts resolve like a copy's.
    case symlink([URL], into: URL)
    case rename(URL, to: String)
    case trash([URL])
    /// Permanently deletes the items (folders with their contents), bypassing the Trash.
    case delete([URL])
    /// Creates a folder named `name` (or `name 2`, `name 3`, … if taken).
    case newFolder(in: URL, name: String = "untitled folder")
    /// Creates an empty file named `name` (or `untitled 2.txt`, … if taken).
    case newFile(in: URL, name: String = "untitled.txt")
    /// Moves each item to exactly `to` (undo of move/rename/trash); fails if `to` is taken.
    case restore([FileMove])
    /// Zips the items (all in one folder) into `Name.zip` / `Archive.zip` next to them, encrypted
    /// with `password` if given. See `Archive`.
    case compress([URL], password: String? = nil, encryption: Archive.Encryption = .aes256)
    /// Extracts each archive next to itself. See `Archive.extract`.
    case extract([URL])
    /// Sets each item's Finder tags (`TagChange.new`); undone by setting `old` back.
    case setTags([TagChange])
}

/// One item's tags before and after a `setTags`.
struct TagChange: Sendable, Equatable {
    let url: URL
    let old: [String]
    let new: [String]

    /// Toggles `tag` on `items` (URL and current tags), as Finder's tag menu does: removed from all
    /// if every item has it, else added to the ones without it. Unchanged items are left out.
    static func toggling(_ tag: String, on items: [(url: URL, tags: [String])]) -> [TagChange] {
        let remove = items.allSatisfy { $0.tags.contains(tag) }
        return items.compactMap { item in
            if remove { return TagChange(url: item.url, old: item.tags, new: item.tags.filter { $0 != tag }) }
            return item.tags.contains(tag) ? nil : TagChange(url: item.url, old: item.tags, new: item.tags + [tag])
        }
    }
}

/// An item an operation produced: `from` is its source (a copy's original, a moved/renamed/trashed
/// item's old location), `to` the resulting item. For a new folder/file, archive or extracted item both are the new item.
struct FileMove: Sendable, Equatable {
    let from: URL
    let to: URL
}

extension FileOperation {
    /// The operation that reverts this one, given the `FileMove`s it produced; nil if there's nothing
    /// to undo or it can't be undone (delete). Copies, symlinks, new folders/files, archives and extracted items go to the Trash, like Finder's undo.
    /// `changes` may cover only the first items, if the operation was stopped or failed partway.
    func undo(after changes: [FileMove]) -> FileOperation? {
        switch self {
        case .copy, .symlink, .newFolder, .newFile, .compress, .extract:
            return changes.isEmpty ? nil : .trash(changes.map(\.to))
        case .move, .rename, .trash, .restore:
            let moves = changes.filter { $0.from != $0.to }.map { FileMove(from: $0.to, to: $0.from) }
            return moves.isEmpty ? nil : .restore(moves)
        case .delete:
            return nil
        case .setTags(let tagChanges):
            let done = tagChanges.prefix(changes.count) // one change per item, in order
            return done.isEmpty ? nil : .setTags(done.map { TagChange(url: $0.url, old: $0.new, new: $0.old) })
        }
    }
}

/// A copy/move/symlink destination that already exists.
struct FileConflict: Sendable, Equatable {
    let source: URL
    let destination: URL
}

/// The user's answer to a `FileConflict`. `applyToAll` reuses it for the rest of the operation.
struct ConflictDecision: Sendable, Equatable {
    enum Resolution: Sendable, Equatable {
        /// Copy/move, then delete the existing item (kept if the copy/move fails).
        case replace
        /// Copy/move under a free name (`name 2.ext`).
        case keepBoth
        case skip
        /// Abort the operation; the job throws `CancellationError`.
        case stop
    }

    var resolution: Resolution
    var applyToAll = false
}

/// Asked once per conflict (unless a previous answer had `applyToAll`). Called off the main actor.
typealias ConflictResolver = @Sendable (FileConflict) async -> ConflictDecision

/// Asked for the password of an encrypted archive being extracted, again (`isRetry`) after a wrong one; nil stops
/// the operation. Called off the main actor.
typealias PasswordResolver = @Sendable (_ archive: URL, _ isRetry: Bool) async -> String?

struct FileOperationProgress: Sendable, Equatable {
    var completedItems = 0
    var totalItems = 0
    /// Data bytes copied so far; stays 0 for operations that don't copy data (rename, trash, delete,
    /// same-volume move, same-volume copy on a cloning volume).
    var completedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    /// The top-level item being processed.
    var currentItem: URL?
}

enum FileOperationError: Error, Equatable {
    /// Rename target name is taken by another item.
    case alreadyExists(String)
    /// Empty, `.`/`..`, or containing `/` or `:`.
    case invalidName(String)
    /// Copying/moving a folder into itself or one of its subfolders.
    case destinationInsideSource(URL)
    /// "Replace" would delete a folder that contains the item being copied/moved/linked.
    case replaceWouldDeleteSource(URL)
    case copyFailed(URL, POSIXErrorCode)
    /// "Replace" put the new item in place but couldn't (fully) delete the old one, now at `leftover`.
    case replacedItemNotDeleted(URL, leftover: URL)
    /// Compressing or extracting failed, with the reason (usually the tool's last line of output).
    case archiveFailed(String)
}

extension FileOperationError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .alreadyExists(let name): "The name “\(name)” is already taken. Please choose a different name."
        case .invalidName(let name): "“\(name)” can’t be used as a name. Names can’t be empty or contain “/” or “:”."
        case .destinationInsideSource(let url): "“\(url.lastPathComponent)” can’t be put inside itself."
        case .replaceWouldDeleteSource(let url): "“\(url.lastPathComponent)” can’t be replaced because it contains the item being moved, copied or linked."
        case .copyFailed(let url, let code): "“\(url.lastPathComponent)” couldn’t be copied: \(String(cString: strerror(code.rawValue)))."
        case .replacedItemNotDeleted(let url, let leftover): "“\(url.lastPathComponent)” was replaced, but the old item couldn’t be deleted. What’s left of it is in the same folder, hidden, as “\(leftover.lastPathComponent)”."
        case .archiveFailed(let reason): reason
        }
    }
}

/// What an operation did: the items it completed, and what ended it early, if anything.
struct FileOperationOutcome: Sendable {
    var changes: [FileMove] = []
    /// `CancellationError` on cancel or "Stop". `changes` were still made.
    var error: (any Error)?
}

/// A queued operation. Read `progress` for UI, await `result()` for the resulting URLs, `cancel()` to stop.
struct FileOperationJob: Sendable {
    let operation: FileOperation
    /// Latest-value stream of progress; finishes when the job ends.
    let progress: AsyncStream<FileOperationProgress>
    let task: Task<FileOperationOutcome, Never>

    /// URLs of the items the operation produced (copies, moved/renamed items, trashed locations,
    /// the new folder; none for a delete), excluding skipped ones. Throws `CancellationError` on cancel or "Stop".
    func result() async throws -> [URL] { try await changes().map(\.to) }

    /// Like `result()`, paired with each item's source; feed to `FileOperation.undo(after:)`.
    func changes() async throws -> [FileMove] {
        let outcome = await outcome()
        if let error = outcome.error { throw error }
        return outcome.changes
    }

    /// Like `changes()`, but with the items completed before an error or cancel, too.
    func outcome() async -> FileOperationOutcome { await task.value }

    /// Cancels the job; a copy in progress stops mid-file and its partial destination is removed.
    func cancel() { task.cancel() }
}

/// Runs file operations one at a time, in submission order, off the main actor.
///
/// The actor only orders jobs; the blocking filesystem work runs in `FileOperationRunner` so
/// enqueueing never waits for a running copy.
actor FileOperationQueue {
    private let runner: FileOperationRunner
    private var tail: Task<Void, Never>?

    /// `isSameVolume` and `trashItem` are injectable so tests can exercise cross-volume moves and
    /// trashing without a second disk or touching the user's Trash.
    init(
        isSameVolume: @escaping @Sendable (URL, URL) -> Bool = FileOperationRunner.isSameVolume,
        trashItem: @escaping @Sendable (URL) throws -> URL? = FileOperationRunner.trashItem
    ) {
        runner = FileOperationRunner(isSameVolume: isSameVolume, trashItem: trashItem)
    }

    /// Queues `operation` behind all previously queued ones. `resolveConflict` defaults to `.stop`, and
    /// `resolvePassword` to stopping, too.
    func enqueue(
        _ operation: FileOperation,
        resolveConflict: @escaping ConflictResolver = { _ in ConflictDecision(resolution: .stop) },
        resolvePassword: @escaping PasswordResolver = { _, _ in nil }
    ) -> FileOperationJob {
        let (stream, continuation) = AsyncStream.makeStream(
            of: FileOperationProgress.self, bufferingPolicy: .bufferingNewest(1)
        )
        let previous = tail, runner = runner
        let task = Task<FileOperationOutcome, Never> {
            defer { continuation.finish() }
            await previous?.value
            return await runner.run(operation, resolvePassword: resolvePassword, resolveConflict: resolveConflict) { continuation.yield($0) }
        }
        tail = Task { _ = await task.value }
        return FileOperationJob(operation: operation, progress: stream, task: task)
    }
}

/// The filesystem side of `FileOperationQueue`. Stateless apart from its injected hooks.
struct FileOperationRunner: Sendable {
    let isSameVolume: @Sendable (URL, URL) -> Bool
    let trashItem: @Sendable (URL) throws -> URL?

    @concurrent
    func run(
        _ operation: FileOperation,
        resolvePassword: PasswordResolver,
        resolveConflict: ConflictResolver,
        report: @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationOutcome {
        var outcome = FileOperationOutcome()
        do {
            try Task.checkCancellation()
            try await perform(operation, resolvePassword: resolvePassword, resolveConflict: resolveConflict, report: report, changes: &outcome.changes)
        } catch {
            outcome.error = error
        }
        return outcome
    }

    /// Appends each item to `changes` as it's completed, so they're known if a later one throws.
    private func perform(
        _ operation: FileOperation,
        resolvePassword: PasswordResolver,
        resolveConflict: ConflictResolver,
        report: @Sendable (FileOperationProgress) -> Void,
        changes: inout [FileMove]
    ) async throws {
        switch operation {
        case .copy(let sources, let folder):
            try await transfer(sources, into: folder, as: .copy, resolveConflict: resolveConflict, report: report, changes: &changes)
        case .move(let sources, let folder):
            try await transfer(sources, into: folder, as: .move, resolveConflict: resolveConflict, report: report, changes: &changes)
        case .symlink(let sources, let folder):
            try await transfer(sources, into: folder, as: .symlink, resolveConflict: resolveConflict, report: report, changes: &changes)
        case .rename(let url, let name):
            changes.append(FileMove(from: url, to: try rename(url, to: name)))
        case .trash(let urls):
            var progress = FileOperationProgress(totalItems: urls.count)
            for url in urls {
                try Task.checkCancellation()
                progress.currentItem = url
                report(progress)
                changes.append(FileMove(from: url, to: try trashItem(url) ?? url))
                progress.completedItems += 1
                report(progress)
            }
        case .delete(let urls):
            var progress = FileOperationProgress(totalItems: urls.count)
            for url in urls {
                try Task.checkCancellation()
                progress.currentItem = url
                report(progress)
                try FileManager.default.removeItem(at: url)
                progress.completedItems += 1
                report(progress)
            }
        case .newFolder(let parent, let name):
            try Self.validate(name)
            let folderName = Self.keepBothName(for: name, splitExtension: false) {
                FileManager.default.fileExists(atPath: parent.appending(path: $0).path)
            }
            let url = parent.appending(path: folderName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            report(FileOperationProgress(completedItems: 1, totalItems: 1, currentItem: url))
            changes.append(FileMove(from: url, to: url))
        case .newFile(let parent, let name):
            try Self.validate(name)
            let fileName = Self.keepBothName(for: name, splitExtension: true) {
                FileManager.default.fileExists(atPath: parent.appending(path: $0).path)
            }
            let url = parent.appending(path: fileName, directoryHint: .notDirectory)
            try Data().write(to: url, options: .withoutOverwriting)
            report(FileOperationProgress(completedItems: 1, totalItems: 1, currentItem: url))
            changes.append(FileMove(from: url, to: url))
        case .compress(let urls, let password, let encryption):
            guard !urls.isEmpty else { return }
            let archive = try await Archive.create(urls, password: password, encryption: encryption, report: report)
            changes.append(FileMove(from: archive, to: archive))
        case .extract(let archives):
            var progress = FileOperationProgress(totalItems: archives.count)
            for archive in archives {
                try Task.checkCancellation()
                progress.currentItem = archive
                report(progress)
                let item = try await Archive.extract(archive, resolvePassword: resolvePassword)
                changes.append(FileMove(from: item, to: item))
                progress.completedItems += 1
                report(progress)
            }
        case .setTags(let tagChanges):
            for change in tagChanges {
                try Task.checkCancellation()
                var url = change.url
                var values = URLResourceValues()
                values.tagNames = change.new
                try url.setResourceValues(values)
                changes.append(FileMove(from: change.url, to: change.url))
            }
        case .restore(let moves):
            var progress = FileOperationProgress(totalItems: moves.count)
            for move in moves {
                try Task.checkCancellation()
                progress.currentItem = move.from
                report(progress)
                if Self.exists(move.to) { throw FileOperationError.alreadyExists(move.to.lastPathComponent) }
                try FileManager.default.moveItem(at: move.from, to: move.to)
                changes.append(move)
                progress.completedItems += 1
                report(progress)
            }
        }
    }

    // MARK: Copy / move / symlink

    private enum TransferKind { case copy, move, symlink }

    private func transfer(
        _ sources: [URL],
        into folder: URL,
        as kind: TransferKind,
        resolveConflict: ConflictResolver,
        report: @Sendable (FileOperationProgress) -> Void,
        changes: inout [FileMove]
    ) async throws {
        // Only byte copies are sized up front: renames and clones finish without copying data.
        let canClone = Self.supportsCloning(folder)
        let methods = sources.map { source -> TransferMethod in
            if kind == .symlink { return .symlink }
            guard isSameVolume(source, folder) else { return .copy }
            return kind == .move ? .rename : canClone ? .clone : .copy
        }
        var progress = FileOperationProgress(totalItems: sources.count)
        progress.totalBytes = zip(sources, methods).reduce(0) { $0 + ($1.1 == .copy ? Self.dataSize(of: $1.0) : 0) }
        report(progress)

        var standingDecision: ConflictDecision.Resolution?
        for (source, method) in zip(sources, methods) {
            try Task.checkCancellation()
            progress.currentItem = source
            report(progress)
            defer { progress.completedItems += 1; report(progress) }

            var destination = folder.appending(path: source.lastPathComponent)
            var replaces = false
            // Unlike a copy, a link to a folder may sit inside that folder.
            if kind != .symlink, Self.contains(source, folder) {
                throw FileOperationError.destinationInsideSource(source)
            }
            if Self.exists(destination) {
                if Self.isSameEntry(source, destination) {
                    // Moving into its own folder is a no-op; copying there duplicates (Finder's ⌘D), linking adds a link beside it.
                    if kind == .move { continue }
                    destination = Self.freeDestination(for: source, in: folder)
                } else {
                    let resolution: ConflictDecision.Resolution
                    if let standingDecision {
                        resolution = standingDecision
                    } else {
                        let decision = await resolveConflict(FileConflict(source: source, destination: destination))
                        if decision.applyToAll { standingDecision = decision.resolution }
                        resolution = decision.resolution
                    }
                    switch resolution {
                    case .replace:
                        if Self.contains(destination, source.deletingLastPathComponent()) {
                            throw FileOperationError.replaceWouldDeleteSource(destination)
                        }
                        replaces = true
                    case .keepBoth: destination = Self.freeDestination(for: source, in: folder)
                    case .skip: continue
                    case .stop: throw CancellationError()
                    }
                }
            }

            // The replaced item is only set aside until the new one is in place, so a failure or cancel can bring it back.
            let replaced = replaces ? folder.appending(path: ".pairpane-replaced-\(UUID().uuidString)") : nil
            if let replaced { try FileManager.default.moveItem(at: destination, to: replaced) }
            do {
                switch method {
                case .rename:
                    try FileManager.default.moveItem(at: source, to: destination)
                case .clone:
                    try Self.copy(source, to: destination, clone: true)
                case .copy:
                    let bytesBefore = progress.completedBytes
                    try Self.copy(source, to: destination, clone: false) { copied in
                        progress.completedBytes = bytesBefore + copied
                        report(progress)
                    }
                case .symlink:
                    // A link can be made to anything; don't leave a dangling one.
                    guard Self.exists(source) else {
                        throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: source.path])
                    }
                    try FileManager.default.createSymbolicLink(atPath: destination.path, withDestinationPath: source.path)
                }
            } catch {
                if let replaced { try FileManager.default.moveItem(at: replaced, to: destination) }
                throw error
            }
            var leftover: URL?
            if let replaced {
                do { try FileManager.default.removeItem(at: replaced) } catch { leftover = replaced }
            }
            // A move by copying: the source goes only once its copy is in place.
            if kind == .move, method == .copy { try FileManager.default.removeItem(at: source) }
            changes.append(FileMove(from: source, to: destination))
            if let leftover { throw FileOperationError.replacedItemNotDeleted(destination, leftover: leftover) }
        }
    }

    /// How `transfer` puts one source into the destination folder.
    private enum TransferMethod {
        /// Same-volume move: a rename, no data copied.
        case rename
        /// Same-volume copy on a volume that supports cloning (APFS): copy-on-write, near-instant.
        case clone
        /// Byte copy with progress (other volume, or no cloning); a move then deletes the source.
        case copy
        /// Symbolic link to the source, on any volume.
        case symlink
    }

    /// Copies `source` (file, folder or package, recursively, with metadata) via `copyfile(3)`.
    /// With `clone`, each file is cloned (copy-on-write) where possible, falling back to a byte copy.
    /// `onBytes` gets the running total of data bytes copied for this item (cloned files report none).
    /// Honors task cancellation between files and chunks; on any failure the partial destination is removed.
    private static func copy(_ source: URL, to destination: URL, clone: Bool, onBytes: (Int64) -> Void = { _ in }) throws {
        try withoutActuallyEscaping(onBytes) { onBytes in
            let context = CopyContext(onBytes: onBytes)
            let state = copyfile_state_alloc()
            defer { copyfile_state_free(state) }
            let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
                let context = Unmanaged<CopyContext>.fromOpaque(ctx!).takeUnretainedValue()
                if Task.isCancelled { return COPYFILE_QUIT }
                if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                    var copied: off_t = 0
                    copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                    context.record(fileBytes: Int64(copied))
                }
                return COPYFILE_CONTINUE
            }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            let unmanaged = Unmanaged.passRetained(context)
            defer { unmanaged.release() }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), unmanaged.toOpaque())

            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | (clone ? COPYFILE_CLONE : 0))
            if copyfile(source.path, destination.path, state, flags) != 0 {
                let code = POSIXErrorCode(rawValue: errno) ?? .EIO
                try? FileManager.default.removeItem(at: destination)
                if Task.isCancelled || code == .ECANCELED { throw CancellationError() }
                throw FileOperationError.copyFailed(source, code)
            }
        }
    }

    /// Bridges `copyfile`'s per-file byte counter into a running total for the whole item.
    private final class CopyContext {
        private let onBytes: (Int64) -> Void
        private var finishedFilesBytes: Int64 = 0
        private var currentFileBytes: Int64 = 0

        init(onBytes: @escaping (Int64) -> Void) { self.onBytes = onBytes }

        func record(fileBytes: Int64) {
            // The counter restarts at each file of a recursive copy.
            if fileBytes < currentFileBytes { finishedFilesBytes += currentFileBytes }
            currentFileBytes = fileBytes
            onBytes(finishedFilesBytes + currentFileBytes)
        }
    }

    // MARK: Rename

    private func rename(_ url: URL, to name: String) throws -> URL {
        try Self.validate(name)
        let destination = url.deletingLastPathComponent().appending(path: name)
        guard destination.lastPathComponent != url.lastPathComponent else { return url }
        // A case-only rename on a case-insensitive volume "exists" as the same file.
        if Self.exists(destination), !Self.isSameFile(url, destination) {
            throw FileOperationError.alreadyExists(name)
        }
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }

    // MARK: Helpers

    private static func validate(_ name: String) throws {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains(":") {
            throw FileOperationError.invalidName(name)
        }
    }

    /// Whether anything (including a dangling symlink) is at `url`.
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// What's at a path itself (a symlink isn't followed), however the path is spelled.
    private struct EntryID: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            (device, inode) = (info.st_dev, info.st_ino)
        }
    }

    /// Whether both URLs name one directory entry, even via different paths (symlinked parent folder, letter
    /// case, trailing slash). Hard links in different folders are separate entries: deleting one keeps the other.
    private static func isSameEntry(_ a: URL, _ b: URL) -> Bool {
        guard let id = EntryID(a.path), id == EntryID(b.path) else { return false }
        let parents = [a, b].map { EntryID($0.deletingLastPathComponent().resolvingSymlinksInPath().path) }
        return parents[0] != nil && parents[0] == parents[1]
    }

    /// Whether `item` is `folder` or one of its ancestors, along the path as given (which may go through
    /// a symlink that is `item`) or with symlinks resolved.
    private static func contains(_ item: URL, _ folder: URL) -> Bool {
        guard let id = EntryID(item.path) else { return false }
        return [folder.standardizedFileURL, folder.resolvingSymlinksInPath()].contains { url in
            var path = url.path
            while path != "/", !path.isEmpty {
                if EntryID(path) == id { return true }
                path = (path as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let key = URLResourceKey.fileResourceIdentifierKey
        guard let idA = try? a.resourceValues(forKeys: [key]).fileResourceIdentifier,
              let idB = try? b.resourceValues(forKeys: [key]).fileResourceIdentifier
        else { return false }
        return idA.isEqual(idB)
    }

    /// `source`'s name in `folder`, or the next free one (`keepBothName`).
    static func freeDestination(for source: URL, in folder: URL) -> URL {
        let values = try? source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isPlainFolder = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
        let name = keepBothName(for: source.lastPathComponent, splitExtension: !isPlainFolder) {
            exists(folder.appending(path: $0))
        }
        return folder.appending(path: name)
    }

    /// Finder-style "Keep Both" name: `name` if free, else `stem 2.ext`, `stem 3.ext`, …
    /// A trailing ` N` on the stem is continued (`file 2.txt` → `file 3.txt`). Plain folders keep
    /// dots in their name (`v1.2` → `v1.2 2`).
    static func keepBothName(for name: String, splitExtension: Bool, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let ext = splitExtension ? (name as NSString).pathExtension : ""
        var stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var number = 2
        if let space = stem.lastIndex(of: " "), let n = Int(stem[stem.index(after: space)...]), n >= 1 {
            stem = String(stem[..<space])
            number = n + 1
        }
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    private static func supportsCloning(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning) ?? false
    }

    /// Total logical size of regular files at or under `url` (0 if unreadable).
    private static func dataSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isRegularFile == true { return Int64(values.fileSize ?? 0) }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        else { return 0 }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            if let values = try? child.resourceValues(forKeys: keys), values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    // MARK: Default hooks

    static let isSameVolume: @Sendable (URL, URL) -> Bool = { a, b in
        let key = URLResourceKey.volumeIdentifierKey
        guard let volumeA = try? a.resourceValues(forKeys: [key]).volumeIdentifier,
              let volumeB = try? b.resourceValues(forKeys: [key]).volumeIdentifier
        else { return false }
        return volumeA.isEqual(volumeB)
    }

    static let trashItem: @Sendable (URL) throws -> URL? = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}
