import Darwin
import Foundation

/// `FileOperation.compress` and `.extract`, done by the system's command-line tools.
///
/// Compress makes a `.zip` of items next to them, as Finder's does: plain ones with `ditto`, encrypted
/// ones with `bsdtar` (AES-256) or `zip -e` (ZipCrypto). Extract reads zips with `ditto` (which restores
/// Mac metadata), or `bsdtar` for the ones it can't read (AES), tarballs with `bsdtar` and Apple Archives
/// with `aa`. All of these pass the archive's quarantine on to what they extract.
///
/// Passwords are typed into the tool's terminal prompt through a pty, never passed as an argument
/// (which would show them in `ps`).
enum Archive {
    enum Encryption: Sendable, CaseIterable {
        /// WinZip AES-256: strong, but `ditto` and older unzip tools can't open it.
        case aes256
        /// The original zip encryption: easy to break, but every unzip tool opens it.
        case zipCrypto
    }

    /// The longest password `zip` reads (its `IZ_PWLEN`); with a longer one it asks again forever.
    static let maxPasswordLength = 80

    // MARK: Compress

    /// The folder holding all of `urls`, or nil if they're in several folders (or there are none).
    static func folder(of urls: [URL]) -> URL? {
        let folders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        guard folders.count == 1 else { return nil }
        return urls.first?.deletingLastPathComponent()
    }

    /// Finder's archive name: `Name.zip` for one item (`a.txt.zip` for a file), `Archive.zip` for
    /// several, then `… 2.zip`, `… 3.zip` while taken.
    static func name(for sources: [URL], isTaken: (String) -> Bool) -> String {
        let stem = sources.count == 1 ? sources[0].lastPathComponent : "Archive"
        var name = "\(stem).zip", number = 2
        while isTaken(name) {
            name = "\(stem) \(number).zip"
            number += 1
        }
        return name
    }

    /// Zips `sources` (all in one folder) into a free name in that folder and returns the archive.
    /// Several items are staged (cloned on APFS) into a temporary folder so the archive holds them at
    /// its top level. On failure or cancellation the partial archive is removed.
    static func create(
        _ sources: [URL],
        password: String?,
        encryption: Encryption = .aes256,
        report: @Sendable (FileOperationProgress) -> Void
    ) async throws -> URL {
        guard let folder = folder(of: sources) else { throw FileOperationError.archiveFailed("The items must be in the same folder.") }
        if let password, password.isEmpty || password.utf8.count > maxPasswordLength {
            throw FileOperationError.archiveFailed("The password must be 1 to \(maxPasswordLength) bytes long (accented and non-Latin characters take 2 or more).")
        }
        let archive = folder.appending(path: name(for: sources) { FileOperationRunner.exists(folder.appending(path: $0)) })
        report(FileOperationProgress(totalItems: sources.count, currentItem: sources.first))
        do {
            if let password {
                // Relative paths (from the items' folder) are what the archive stores; "./" keeps a leading "-"
                // (or "@", for bsdtar) from being an option.
                let items = sources.map { "./" + $0.lastPathComponent }
                switch encryption {
                case .aes256:
                    try await run(
                        "/usr/bin/bsdtar", ["-c", "--format", "zip", "--options", "zip:encryption=aes256", "-s", "|^\\./||S", "-f", archive.path] + items,
                        in: folder, answering: Prompt(ending: "passphrase:", password: password)
                    )
                case .zipCrypto:
                    try await run(
                        "/usr/bin/zip", ["-q", "-r", "-y", "-e", "./" + archive.lastPathComponent] + items,
                        in: folder, answering: Prompt(ending: "password: ", password: password, count: 2) // enter, verify
                    )
                }
            } else if sources.count == 1 {
                // For a file, --keepParent would store it inside the folder it's in.
                let isFile = try sources[0].resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                try await run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + (isFile ? [] : ["--keepParent"]) + [sources[0].path, archive.path], in: folder)
            } else {
                let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                for source in sources {
                    try Task.checkCancellation()
                    try FileManager.default.copyItem(at: source, to: staging.appending(path: source.lastPathComponent))
                }
                try await run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", staging.path, archive.path], in: folder)
            }
        } catch {
            try? FileManager.default.removeItem(at: archive)
            throw error
        }
        report(FileOperationProgress(completedItems: sources.count, totalItems: sources.count, currentItem: sources.last))
        return archive
    }

    // MARK: Extract

    private static let extensions = ["zip", "tar", "tar.gz", "tgz", "tar.bz2", "tbz", "tbz2", "tar.xz", "txz", "aar"]

    /// `name` without its archive extension (`a.tar.gz` → `a`), or nil if it isn't an archive Extract opens.
    static func stem(of name: String) -> String? {
        let lowercased = name.lowercased()
        guard let ext = extensions.first(where: { lowercased.hasSuffix("." + $0) }) else { return nil }
        let stem = String(name.dropLast(ext.count + 1))
        return stem.isEmpty ? nil : stem
    }

    /// Extracts `archive` next to itself, as Archive Utility does: an archive with one item at its top level
    /// becomes that item, any other a folder named after the archive; both get a free name (`… 2`).
    /// Returns the new item. Everything is unpacked in a temporary folder first, so a failure or
    /// cancellation leaves nothing behind. An encrypted zip asks `resolvePassword` until the password is
    /// right; without one it throws `CancellationError`.
    static func extract(_ archive: URL, resolvePassword: PasswordResolver) async throws -> URL {
        guard var name = stem(of: archive.lastPathComponent) else {
            throw FileOperationError.archiveFailed("“\(archive.lastPathComponent)” isn’t an archive Pairpane can extract.")
        }
        if name.allSatisfy({ $0 == "." }) { name = "Archive" } // "." and ".." aren't names
        let fm = FileManager.default
        let folder = archive.deletingLastPathComponent()
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? fm.removeItem(at: staging) }
        let contents = staging.appending(path: name, directoryHint: .isDirectory)

        var output = ""
        func unpack(_ tool: String, _ arguments: [String], answering prompt: Prompt? = nil) async throws {
            // Anew for each password: a wrong one can leave folders and empty files.
            if FileOperationRunner.exists(contents) { try fm.removeItem(at: contents) }
            try fm.createDirectory(at: contents, withIntermediateDirectories: false)
            output = try await run(tool, arguments, in: contents, answering: prompt)
        }

        switch archive.pathExtension.lowercased() {
        case "aar":
            try await unpack("/usr/bin/aa", ["extract", "-i", archive.path])
        case "zip":
            // zipinfo and unzip take the archive as a wildcard pattern, so give them a link with a plain name.
            let link = staging.appending(path: "\(UUID().uuidString).zip")
            try fm.createSymbolicLink(at: link, withDestinationURL: archive)
            let zip = try await inspectZip(link)
            let tool = zip.needsBsdtar ? "/usr/bin/bsdtar" : "/usr/bin/ditto"
            // bsdtar can't merge Mac metadata (__MACOSX) that is encrypted: extract it as files, dropped below.
            let arguments = zip.needsBsdtar ? ["-x", "--options", "zip:!mac-ext", "-f", archive.path] : ["-x", "-k", archive.path, contents.path]
            if !zip.isEncrypted {
                if !zip.needsBsdtar, try await isDamaged(link) { throw FileOperationError.archiveFailed("The archive is damaged.") }
                try await unpack(tool, arguments)
            }
            var isRetry = false
            while zip.isEncrypted {
                try Task.checkCancellation()
                guard let password = await resolvePassword(archive, isRetry) else { throw CancellationError() }
                try Task.checkCancellation()
                do {
                    if zip.needsBsdtar {
                        try await unpack(tool, arguments, answering: Prompt(ending: "passphrase:", password: password))
                    } else {
                        if try await isDamaged(link, password: password) { throw WrongPassword() }
                        try await unpack(tool, ["--password"] + arguments, answering: Prompt(ending: ": ", password: password))
                    }
                    break
                } catch is WrongPassword {
                    isRetry = true
                }
            }
            let metadata = contents.appending(path: "__MACOSX")
            if zip.needsBsdtar, isMacMetadata(metadata) { try fm.removeItem(at: metadata) }
        default:
            try await unpack("/usr/bin/bsdtar", ["-x", "-f", archive.path])
        }

        let items = try fm.contentsOfDirectory(at: contents, includingPropertiesForKeys: nil)
        // ditto reports success for a damaged zip it got nothing out of.
        guard !items.isEmpty else {
            throw FileOperationError.archiveFailed(reason(in: output) ?? "The archive is empty.")
        }
        let item = items.count == 1 ? items[0] : contents
        let destination = FileOperationRunner.freeDestination(for: item, in: folder)
        try Task.checkCancellation()
        try moveOut(item, to: destination)
        return destination
    }

    /// Only discard a __MACOSX folder containing AppleDouble sidecars alone. The name can also belong to user data.
    private static func isMacMetadata(_ folder: URL) -> Bool {
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
        var foundSidecar = false
        for case let url as URL in entries {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            guard url.lastPathComponent.hasPrefix("._") else { return false }
            foundSidecar = true
        }
        return foundSidecar
    }

    /// Moves `item`; a folder extracted without write permission needs it to change its parent.
    private static func moveOut(_ item: URL, to destination: URL) throws {
        var info = stat()
        guard lstat(item.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let isReadOnlyFolder = info.st_mode & S_IFMT == S_IFDIR && info.st_mode & S_IWUSR == 0
        if isReadOnlyFolder { chmod(item.path, info.st_mode & 0o7777 | S_IWUSR) }
        try FileManager.default.moveItem(at: item, to: destination)
        if isReadOnlyFolder { chmod(destination.path, info.st_mode & 0o7777) }
    }

    /// Whether any entry of a zip is encrypted, and whether any uses a method `ditto` can't read (it knows
    /// only stored and deflated; AES entries are listed as `u099`), from `zipinfo`'s listing.
    private static func inspectZip(_ archive: URL) async throws -> (isEncrypted: Bool, needsBsdtar: Bool) {
        let (status, listing, _) = try await launch("/usr/bin/zipinfo", [archive.lastPathComponent], in: archive.deletingLastPathComponent())
        // ditto can report success on a truncated zip, even with no directory to verify the entries against.
        if status != 0, listing.contains("End-of-central-directory signature not found") {
            throw FileOperationError.archiveFailed("The archive is damaged.")
        }
        var isEncrypted = false, needsBsdtar = false
        // "-rw-r--r--  3.0 unx        7 TX defN 26-Dec-22 22:03 a.txt": T/B is upper case when encrypted.
        for line in listing.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            guard let entry = line.prefixMatch(of: /\S+\s+\d+\.\d\s+\S{3}\s+\d+\s+([tTbB])\S\s+(\S{4})\s/) else { continue }
            if entry.1 == "T" || entry.1 == "B" { isEncrypted = true }
            if entry.2 != "stor", !entry.2.hasPrefix("def") { needsBsdtar = true }
        }
        return (isEncrypted, needsBsdtar)
    }

    /// Whether something in a zip that `ditto` can read fails its CRC or, with `password`, doesn't decrypt.
    /// `ditto` doesn't check: it extracts garbage and reports success, also for the 1 in 256 wrong passwords that
    /// ZipCrypto lets through. `unzip`'s other complaints are left to `ditto`, which does the extracting.
    private static func isDamaged(_ archive: URL, password: String? = nil) async throws -> Bool {
        let (_, output, askedAgain) = try await launch(
            "/usr/bin/unzip", ["-tqq", archive.lastPathComponent], in: archive.deletingLastPathComponent(),
            answering: password.map { Prompt(ending: ": ", password: $0) }
        )
        return askedAgain || output.contains("  bad CRC ") || output.contains("invalid compressed data")
    }

    // MARK: Running tools

    /// A password prompt to expect from a tool: `password` is typed the first `count` times the
    /// output stops at `ending`. (Only the end counts: prompts and messages can hold names of archived files.)
    private struct Prompt {
        let ending: String
        let password: String
        var count = 1
    }

    /// The tool asked for the password again.
    private struct WrongPassword: LocalizedError {
        var errorDescription: String? { "The password wasn’t accepted." }
    }

    /// `launch`, throwing the tool's reason if it fails, and `WrongPassword` if it asks again. Returns its output.
    @discardableResult
    private static func run(_ tool: String, _ arguments: [String], in folder: URL, answering prompt: Prompt? = nil) async throws -> String {
        let (status, output, askedAgain) = try await launch(tool, arguments, in: folder, answering: prompt)
        if askedAgain { throw WrongPassword() }
        let exitedCleanly = status & 0x7f == 0 && (status >> 8) & 0xff == 0
        guard exitedCleanly else { throw FileOperationError.archiveFailed(reason(in: output) ?? "\(tool) failed.") }
        return output
    }

    /// Whether the terminal echoes what's typed: no longer, once a tool is ready to read a password.
    private static func echoes(_ terminal: Int32) -> Bool {
        var settings = termios()
        return tcgetattr(terminal, &settings) != 0 || settings.c_lflag & tcflag_t(ECHO) != 0
    }

    /// The last line of a tool's output that says something.
    private static func reason(in output: String) -> String? {
        output.split(whereSeparator: \.isNewline)
            .last { !$0.allSatisfy(\.isWhitespace) && !$0.contains("Error exit delayed from previous errors") && $0 != "Enter passphrase:" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Runs `tool` in `folder` on a new pty and answers `prompt`; if it asks more often than that, it's
    /// stopped and `askedAgain` is true. A session-leader `sh` opens the pty, which makes it its controlling terminal
    /// (the tools read passwords from /dev/tty), sets it raw (so control characters are passed
    /// literally), then execs the tool, in a UTF-8 locale (an app has none, and `bsdtar`
    /// needs it to mark names as UTF-8).
    private static func launch(
        _ tool: String, _ arguments: [String], in folder: URL, answering prompt: Prompt? = nil
    ) async throws -> (status: Int32, output: String, askedAgain: Bool) {
        try Task.checkCancellation()
        // A line break submits only the prefix. A NUL truncates the write before the final newline.
        if let password = prompt?.password, password.rangeOfCharacter(from: CharacterSet(charactersIn: "\0\r\n")) != nil {
            throw FileOperationError.archiveFailed("Passwords can’t contain line breaks or null characters.")
        }
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(master) }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        var ttyName = [CChar](repeating: 0, count: 128)
        guard grantpt(master) == 0, unlockpt(master) == 0, ptsname_r(master, &ttyName, ttyName.count) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let ttyPath = String(decoding: ttyName.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let script = #"exec <"$1" >"$1" 2>&1; cd -- "$2" || exit 1; /bin/stty raw echo || exit 1; shift 2; export LC_ALL=en_US.UTF-8; exec "$@""#
        let argv = (["/bin/sh", "-c", script, "sh", ttyPath, folder.path, tool] + arguments).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var spawnedPID: pid_t = 0
        let spawned = posix_spawn(&spawnedPID, "/bin/sh", nil, &attributes, argv + [nil], environ)
        guard spawned == 0 else { throw POSIXError(POSIXErrorCode(rawValue: spawned) ?? .EIO) }
        let pid = spawnedPID // immutable copy: the closures below (one @Sendable) capture it

        let result = await withTaskCancellationHandler {
            var output = "", prompts = 0, answered = 0, status: Int32 = 0, exited = false, askedAgain = false
            var buffer = [UInt8](repeating: 0, count: 4096)
            var poller = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            // Poll rather than block on read: the master reads no EOF if the tool dies before opening the pty.
            while true {
                // Some tools (zip, unzip) turn echo off after printing the prompt, discarding what was typed until then.
                if let prompt, answered < min(prompts, prompt.count), !askedAgain, !echoes(master) {
                    answered += 1
                    _ = (prompt.password + "\n").withCString { write(master, $0, strlen($0)) }
                }
                let isAnswering = answered < min(prompts, prompt?.count ?? 0)
                if poll(&poller, 1, isAnswering ? 5 : 100) > 0 {
                    let count = read(master, &buffer, buffer.count)
                    guard count > 0 else { break } // EOF/EIO: the tool closed the terminal
                    output += String(decoding: buffer[..<count], as: UTF8.self)
                    guard let prompt else { continue }
                    if output.hasSuffix(prompt.ending) { prompts += 1 }
                    if prompts > prompt.count {
                        askedAgain = true
                        // Not SIGTERM: readpassphrase(3) catches it, and if it comes just before the read, waits on forever.
                        kill(pid, SIGKILL)
                    }
                } else if exited {
                    break // exited, and its last output is read
                } else {
                    exited = waitpid(pid, &status, WNOHANG) == pid
                    // bsdtar probes the contents even for a .tar. Don't leave the queue waiting
                    // for input if the tool found encryption we didn't expect.
                    if !exited, prompt == nil, !output.isEmpty, !echoes(master) {
                        kill(pid, SIGKILL)
                        askedAgain = true
                    }
                }
            }
            while !exited, waitpid(pid, &status, 0) < 0, errno == EINTR {}
            return (status, output, askedAgain)
        } onCancel: {
            // zip needs to clean up its temporary file. The readers can block on a password despite SIGTERM.
            kill(pid, tool == "/usr/bin/zip" ? SIGTERM : SIGKILL)
        }

        try Task.checkCancellation()
        if prompt == nil, result.2 { throw FileOperationError.archiveFailed("Pairpane can’t open this password-protected archive.") }
        return result
    }
}
