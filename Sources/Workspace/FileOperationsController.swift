import AppKit
import SwiftUI

/// UI side of `FileOperationQueue` for the main window: runs operations, asks about conflicts in a
/// sheet, shows a progress sheet (with Cancel) once an operation takes longer than ~0.5s, reports
/// failures, and selects the results in panes of the originating workspace. Every operation that can be
/// reverted registers its undo (and, once undone, its redo) with `undoManager`, the window's.
@MainActor
final class FileOperationsController {
    let undoManager = UndoManager()
    private let queue = FileOperationQueue()
    private weak var window: NSWindow?

    init(window: NSWindow) {
        self.window = window
    }

    /// Fire-and-forget `run`, for menu actions and drops.
    func perform(_ operation: FileOperation, in workspace: WorkspaceState) {
        Task { await run(operation, in: workspace) }
    }

    /// Asks for confirmation in a sheet, then moves `urls` to the Trash (undoable with ⌘Z).
    func confirmAndTrash(_ urls: [URL], in workspace: WorkspaceState) {
        confirm(
            urls.count == 1
                ? "Move “\(urls.first?.lastPathComponent ?? "")” to the Trash?"
                : "Move these \(urls.count) items to the Trash?",
            detail: "You can undo this with Edit > Undo (⌘Z).",
            button: "Move to Trash",
            isDestructive: false,
            then: .trash(urls), in: workspace
        )
    }

    /// Asks for confirmation in a sheet (the delete can't be undone), then permanently deletes `urls`.
    func confirmAndDelete(_ urls: [URL], in workspace: WorkspaceState) {
        confirm(
            urls.count == 1
                ? "Are you sure you want to delete “\(urls.first?.lastPathComponent ?? "")”?"
                : "Are you sure you want to delete these \(urls.count) items?",
            detail: "\(urls.count == 1 ? "This item" : "These items") will be deleted immediately. You can’t undo this action.",
            button: "Delete",
            isDestructive: true,
            then: .delete(urls), in: workspace
        )
    }

    /// Moves `urls` (items in a Trash folder) back to where they were trashed from (undoable). Items the
    /// Trash has no Put Back record for stay, and an alert names them.
    func putBack(_ urls: [URL], in workspace: WorkspaceState) {
        guard !urls.isEmpty, let window else { return }
        Task {
            let locations = await Trash.originalLocations(of: urls)
            let moves = urls.compactMap { url in locations[url].map { FileMove(from: url, to: $0) } }
            if !moves.isEmpty { await run(.restore(moves), in: workspace) }
            let unknown = urls.filter { locations[$0] == nil }
            guard !unknown.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = unknown.count == 1
                ? "“\(unknown[0].lastPathComponent)” can’t be put back because its original location is unknown."
                : "\(unknown.count) items can’t be put back because their original locations are unknown."
            alert.informativeText = "Drag \(unknown.count == 1 ? "it" : "them") out of the Trash instead."
            await alert.beginSheetModal(for: window)
        }
    }

    /// Lists the Trash folders (`Trash.contents`), asks for confirmation, then permanently deletes everything
    /// in them. Without Full Disk Access it explains how to grant it instead; with nothing in the Trash it beeps.
    func confirmAndEmptyTrash(in workspace: WorkspaceState) {
        guard let window else { return }
        Task {
            let contents: [URL]
            do {
                contents = try await Trash.contents()
            } catch {
                let alert = NSAlert()
                alert.messageText = "The Trash can’t be emptied."
                guard error as? DirectoryLoadError == .permissionDenied else {
                    alert.informativeText = error.localizedDescription
                    await alert.beginSheetModal(for: window)
                    return
                }
                alert.informativeText = "Pairpane needs Full Disk Access to empty the Trash. Turn it on for Pairpane in System Settings ▸ Privacy & Security ▸ Full Disk Access."
                alert.addButton(withTitle: "Open Privacy Settings")
                alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                if await alert.beginSheetModal(for: window) == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(Trash.fullDiskAccessSettings)
                }
                return
            }
            guard !contents.isEmpty else { return NSSound.beep() }
            confirm(
                "Are you sure you want to permanently erase the items in the Trash?",
                detail: "\(contents.count == 1 ? "1 item" : "\(contents.count.formatted()) items") will be deleted immediately. You can’t undo this action.",
                button: "Empty Trash",
                isDestructive: true,
                then: .delete(contents), in: workspace
            )
        }
    }

    /// Asks for a password (twice) and the encryption in a sheet, then zips `urls` encrypted with it.
    /// Compress (Return) is enabled only while both fields hold the same password of 1 to `Archive.maxPasswordLength`
    /// bytes; Esc cancels.
    func askPasswordAndCompress(_ urls: [URL], in workspace: WorkspaceState) {
        guard !urls.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Compress \(Self.describe(urls)) with a password"
        alert.informativeText = """
            AES-256 is strong, but opening the archive takes Pairpane or another app that supports it, such as 7-Zip or Keka. ZipCrypto opens almost anywhere but is easy to break: don’t rely on it to protect sensitive files. Neither hides the names of the files.

            The password can be up to \(Archive.maxPasswordLength) bytes long (accented and non-Latin characters take 2 or more).
            """
        let compress = alert.addButton(withTitle: "Compress")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let matcher = PasswordMatcher(button: compress)
        alert.accessoryView = matcher.view
        alert.layout() // before setting the first responder, or NSAlert's own layout may hand it to a button
        alert.window.initialFirstResponder = matcher.password
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            await run(.compress(urls, password: matcher.password.stringValue, encryption: matcher.encryption), in: workspace)
        }
    }

    /// Warning sheet that runs `operation` on confirmation. Esc cancels.
    private func confirm(
        _ message: String, detail: String, button: String, isDestructive: Bool, then operation: FileOperation,
        in workspace: WorkspaceState
    ) {
        guard !operation.sources.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        // AppKit removes the default Return shortcut from destructive alert buttons.
        alert.addButton(withTitle: button).hasDestructiveAction = isDestructive
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        Task {
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            // Trash/delete act on the active pane's selection: once done, select the row below it (like Finder).
            let pane = workspace.activePane, removed = operation.sources
            let next = pane.rowAfterRemoving(removed)
            guard await run(operation, in: workspace) != nil, let next,
                  pane.selection.isSubset(of: Set(removed)) else { return }
            pane.selection = [next]
        }
    }

    /// Runs `operation` after everything queued before it and registers its undo. Returns the resulting
    /// URLs (already selected in panes showing them), or nil if it failed (an alert was shown) or was cancelled;
    /// the items completed until then can still be undone.
    @discardableResult
    func run(_ operation: FileOperation, in workspace: WorkspaceState) async -> [URL]? {
        let outcome = await execute(operation, in: workspace)
        if let undo = operation.undo(after: outcome.changes) {
            registerUndo(Task { undo }, name: operation.actionName, in: workspace)
        }
        return outcome.error == nil ? outcome.changes.map(\.to) : nil
    }

    /// Registers `operation` (resolved once the operation it reverts has finished) as the next undo,
    /// or as the next redo when called while undoing. Running it registers its own inverse the same way,
    /// so undo and redo can alternate. The registration has to happen synchronously inside the undo
    /// handler to land on the redo stack, hence the not-yet-known operation as a task.
    private func registerUndo(_ operation: Task<FileOperation?, Never>, name: String, in workspace: WorkspaceState?) {
        undoManager.registerUndo(withTarget: self) { [weak workspace] controller in
            controller.registerUndo(Task {
                guard let undo = await operation.value else { return nil }
                return undo.undo(after: await controller.execute(undo, in: workspace).changes)
            }, name: name, in: workspace)
        }
        undoManager.setActionName(name)
    }

    /// Runs `operation` with conflict, progress and error UI.
    private func execute(_ operation: FileOperation, in workspace: WorkspaceState?) async -> FileOperationOutcome {
        let offerApplyToAll = operation.sources.count > 1
        let job = await queue.enqueue(operation) { [weak self] conflict in
            await self?.resolve(conflict, of: operation, offerApplyToAll: offerApplyToAll)
                ?? ConflictDecision(resolution: .stop)
        } resolvePassword: { [weak self] archive, isRetry in
            await self?.askPassword(for: archive, isRetry: isRetry)
        }
        let progress = OperationProgress(title: Self.title(for: operation)) { job.cancel() }
        let updates = Task {
            for await value in job.progress { progress.value = value }
        }
        let sheet = Task { () throws -> NSWindow? in
            try await Task.sleep(for: .milliseconds(500))
            // Wait out other sheets (a conflict alert, another job's progress) instead of queueing behind them.
            while window?.attachedSheet != nil { try await Task.sleep(for: .milliseconds(100)) }
            return presentProgress(progress)
        }

        let outcome = await job.outcome()
        sheet.cancel()
        updates.cancel()
        if let shown = try? await sheet.value { window?.endSheet(shown) }

        if operation.revealsResults, let workspace { await select(outcome.changes.map(\.to), in: workspace) }
        // Cancel / "Stop": the user already knows.
        if let error = outcome.error, !(error is CancellationError) { showError(error, for: operation) }
        return outcome
    }

    // MARK: Conflicts

    /// Conflict sheet (on top of the progress sheet if it's showing). Default button is the
    /// non-destructive Keep Both; Esc stops. Skip and "Apply to All" only show for multi-item operations.
    private func resolve(_ conflict: FileConflict, of operation: FileOperation, offerApplyToAll: Bool) async -> ConflictDecision {
        guard let host = window?.attachedSheet ?? window else { return ConflictDecision(resolution: .stop) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let folder = FileManager.default.displayName(atPath: conflict.destination.deletingLastPathComponent().path)
        alert.messageText = "An item named “\(conflict.destination.lastPathComponent)” already exists in “\(folder)”."
        let replacement = switch operation {
        case .move: "the one you’re moving"
        case .symlink: "a symlink to the one you copied"
        default: "the one you’re copying"
        }
        alert.informativeText = "Do you want to replace it with \(replacement)? Replacing deletes the existing item."
        var resolutions: [ConflictDecision.Resolution] = [.keepBoth, .replace]
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        if offerApplyToAll {
            alert.addButton(withTitle: "Skip")
            resolutions.append(.skip)
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to All"
        }
        alert.addButton(withTitle: "Stop").keyEquivalent = "\u{1b}"
        resolutions.append(.stop)

        let response = await alert.beginSheetModal(for: host)
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let resolution = resolutions.indices.contains(index) ? resolutions[index] : .stop
        return ConflictDecision(resolution: resolution, applyToAll: alert.suppressionButton?.state == .on)
    }

    // MARK: Password of an archive being extracted

    /// Password sheet (on top of the progress sheet if it's showing); nil on Cancel (Esc).
    private func askPassword(for archive: URL, isRetry: Bool) async -> String? {
        guard !Task.isCancelled, let host = window?.attachedSheet ?? window else { return nil }
        let alert = NSAlert()
        alert.messageText = "“\(archive.lastPathComponent)” is protected with a password"
        alert.informativeText = isRetry ? "That password is incorrect, or the archive is damaged. Try again." : "Enter the password to extract it."
        alert.addButton(withTitle: "Extract")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.layout() // before setting the first responder, as in askPasswordAndCompress
        alert.window.initialFirstResponder = field
        guard await alert.beginSheetModal(for: host) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    // MARK: Progress, errors, results

    private func presentProgress(_ progress: OperationProgress) -> NSWindow? {
        guard let window else { return nil }
        let hosting = NSHostingController(rootView: OperationProgressView(progress: progress))
        hosting.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: hosting)
        window.beginSheet(sheet)
        return sheet
    }

    private func showError(_ error: any Error, for operation: FileOperation) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Self.failureTitle(for: operation)
        alert.informativeText = error.localizedDescription
        if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
    }

    /// Selects `urls` in every pane currently showing their folder (or an expanded subfolder), not in virtual folders
    /// (Finder selects pasted, moved and renamed items). Reloads first so the new items are listed before selecting them.
    private func select(_ urls: [URL], in workspace: WorkspaceState) async {
        let byFolder = Dictionary(grouping: urls) { $0.deletingLastPathComponent().standardizedFileURL.path }
        for pane in [workspace.left, workspace.right] {
            guard let folder = pane.currentURL else { continue }
            let shown = ([folder] + pane.expanded.keys).flatMap { byFolder[$0.standardizedFileURL.path] ?? [] }
            guard !shown.isEmpty else { continue }
            await pane.selectOperationResults(shown)
        }
    }

    private static func title(for operation: FileOperation) -> String {
        switch operation {
        case .copy(let urls, let folder): "Copying \(describe(urls)) to “\(folder.lastPathComponent)”"
        case .move(let urls, let folder): "Moving \(describe(urls)) to “\(folder.lastPathComponent)”"
        case .symlink(let urls, let folder): "Linking \(describe(urls)) in “\(folder.lastPathComponent)”"
        case .trash(let urls): "Moving \(describe(urls)) to the Trash"
        case .delete(let urls): "Deleting \(describe(urls))"
        case .rename(let url, _): "Renaming “\(url.lastPathComponent)”"
        case .newFolder: "Creating a folder"
        case .newFile: "Creating a file"
        case .restore(let moves): "Moving \(describe(moves.map(\.from))) back"
        case .compress(let urls, _, _): "Compressing \(describe(urls))"
        case .extract(let urls): "Extracting \(describe(urls))"
        case .setTags(let changes): "Tagging \(describe(changes.map(\.url)))"
        }
    }

    private static func failureTitle(for operation: FileOperation) -> String {
        switch operation {
        case .copy(let urls, _): "Couldn’t copy \(describe(urls))"
        case .move(let urls, _): "Couldn’t move \(describe(urls))"
        case .symlink(let urls, _): "Couldn’t create a symlink to \(describe(urls))"
        case .trash(let urls): "Couldn’t move \(describe(urls)) to the Trash"
        case .delete(let urls): "Couldn’t delete \(describe(urls))"
        case .rename(let url, _): "Couldn’t rename “\(url.lastPathComponent)”"
        case .newFolder: "Couldn’t create the folder"
        case .newFile: "Couldn’t create the file"
        case .restore(let moves): "Couldn’t move \(describe(moves.map(\.from))) back"
        case .compress(let urls, _, _): "Couldn’t compress \(describe(urls))"
        case .extract(let urls): "Couldn’t extract \(describe(urls))"
        case .setTags(let changes): "Couldn’t change the tags of \(describe(changes.map(\.url)))"
        }
    }

    private static func describe(_ urls: [URL]) -> String {
        urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items"
    }
}

private extension FileOperation {
    var sources: [URL] {
        switch self {
        case .copy(let urls, _), .move(let urls, _), .symlink(let urls, _), .trash(let urls), .delete(let urls), .compress(let urls, _, _), .extract(let urls): urls
        case .rename(let url, _): [url]
        case .newFolder, .newFile: []
        case .restore(let moves): moves.map(\.from)
        case .setTags(let changes): changes.map(\.url)
        }
    }

    /// Edit menu "Undo …"/"Redo …" name of the action.
    var actionName: String {
        switch self {
        case .copy: "Copy"
        case .move, .restore: "Move"
        case .symlink: "Paste as Symlink"
        case .rename: "Rename"
        case .trash: "Move to Trash"
        case .delete: "Delete"
        case .newFolder: "New Folder"
        case .newFile: "New File"
        case .compress: "Compress"
        case .extract: "Extract"
        case .setTags: "Change Tags"
        }
    }

    /// Trashed and deleted items leave the pane, so there's nothing to select afterwards.
    var revealsResults: Bool {
        switch self {
        case .trash, .delete: false
        default: true
        }
    }
}

// MARK: - Password sheet

/// The Compress with Password sheet's two secure fields and encryption pop-up; enables `button` only while they match and hold 1 to
/// `Archive.maxPasswordLength` bytes.
@MainActor
private final class PasswordMatcher: NSObject, NSTextFieldDelegate {
    let password = NSSecureTextField()
    let verify = NSSecureTextField()
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 86))
    private let encryptionPopUp = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
    var encryption: Archive.Encryption { Archive.Encryption.allCases[encryptionPopUp.indexOfSelectedItem] }
    private let button: NSButton

    init(button: NSButton) {
        self.button = button
        super.init()
        button.isEnabled = false
        for (field, placeholder, y) in [(password, "Password", 62.0), (verify, "Verify", 32.0)] {
            field.placeholderString = placeholder
            field.frame = NSRect(x: 0, y: y, width: 240, height: 24)
            field.delegate = self
            view.addSubview(field)
        }
        encryptionPopUp.addItems(withTitles: Archive.Encryption.allCases.map {
            switch $0 {
            case .aes256: "AES-256 (strong)"
            case .zipCrypto: "ZipCrypto (weak, most compatible)"
            }
        })
        encryptionPopUp.setAccessibilityLabel("Encryption")
        view.addSubview(encryptionPopUp)
        password.nextKeyView = verify
        verify.nextKeyView = encryptionPopUp
        encryptionPopUp.nextKeyView = password
    }

    func controlTextDidChange(_ notification: Notification) {
        let value = password.stringValue
        button.isEnabled = (1...Archive.maxPasswordLength).contains(value.utf8.count) && value == verify.stringValue
    }
}

// MARK: - Progress sheet

@Observable @MainActor
private final class OperationProgress {
    let title: String
    var value = FileOperationProgress()
    let cancel: () -> Void

    init(title: String, cancel: @escaping () -> Void) {
        self.title = title
        self.cancel = cancel
    }
}

private struct OperationProgressView: View {
    let progress: OperationProgress

    var body: some View {
        let value = progress.value
        VStack(alignment: .leading, spacing: 10) {
            Text(progress.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 12) {
                if let fraction = Self.fraction(value) {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Button("Cancel", role: .cancel, action: progress.cancel)
                    .keyboardShortcut(.cancelAction)
            }
            Text(Self.detail(value))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420)
    }

    /// Bytes when the operation copies data, otherwise items; nil (indeterminate) until the first item is done, so a
    /// long single step (compress, trashing one big folder) doesn't sit at an empty bar.
    private static func fraction(_ value: FileOperationProgress) -> Double? {
        if value.totalBytes > 0 { return Double(value.completedBytes) / Double(value.totalBytes) }
        guard value.totalItems > 0, value.completedItems > 0 else { return nil }
        return Double(value.completedItems) / Double(value.totalItems)
    }

    private static func detail(_ value: FileOperationProgress) -> String {
        let items = "\(min(value.completedItems + 1, value.totalItems)) of \(value.totalItems)"
        guard value.totalBytes > 0 else { return items }
        let bytes = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return "\(items) — \(bytes(value.completedBytes)) of \(bytes(value.totalBytes))"
    }
}
