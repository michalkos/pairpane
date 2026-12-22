import Foundation
import Testing
@testable import Pairpane

struct ArchiveTests {
    let dir: TempDirectory
    let fm = FileManager.default

    init() throws {
        dir = try TempDirectory()
    }

    /// Runs a command-line tool to completion and returns its exit status.
    @discardableResult
    private func tool(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Relative path → contents ("/" for folders) of everything under `folder`.
    private func tree(_ folder: URL) -> [String: String] {
        var result: [String: String] = [:]
        let base = folder.standardizedFileURL.path + "/"
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey])! {
            let path = String(url.standardizedFileURL.path.dropFirst(base.count))
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            result[path] = isFolder ? "/" : (try? String(contentsOf: url, encoding: .utf8)) ?? "<binary>"
        }
        return result
    }

    @Test(arguments: [
        (["/x/a.txt"], [String](), "a.txt.zip"),
        (["/x/Photos"], ["Photos.zip"], "Photos 2.zip"),
        (["/x/a.txt", "/x/b"], [], "Archive.zip"),
        (["/x/a.txt", "/x/b"], ["Archive.zip", "Archive 2.zip"], "Archive 3.zip"),
    ])
    func namesLikeFinder(paths: [String], taken: [String], expected: String) {
        #expect(Archive.name(for: paths.map { URL(filePath: $0) }) { taken.contains($0) } == expected)
    }

    @Test func itemsMustShareAFolder() {
        #expect(Archive.folder(of: [URL(filePath: "/x/a"), URL(filePath: "/x/b/")]) == URL(filePath: "/x/"))
        #expect(Archive.folder(of: [URL(filePath: "/x/a"), URL(filePath: "/y/b")]) == nil)
        #expect(Archive.folder(of: []) == nil)
    }

    @Test func compressesOneFolderWithItAtTheTop() async throws {
        let folder = try dir.folder("src/Photos")
        try dir.file("src/Photos/a.txt", contents: "a")
        try dir.file("src/Photos/sub/.hidden", contents: "h")

        let result = try await FileOperationQueue().enqueue(.compress([folder])).result()
        #expect(result == [dir.url.appending(path: "src/Photos.zip")])

        let out = try dir.folder("out")
        #expect(try tool("/usr/bin/ditto", ["-x", "-k", result[0].path, out.path]) == 0)
        #expect(tree(out) == ["Photos": "/", "Photos/a.txt": "a", "Photos/sub": "/", "Photos/sub/.hidden": "h"])
    }

    @Test func compressesSeveralItemsAtTheTopLevel() async throws {
        let a = try dir.file("src/a.txt", contents: "a")
        let sub = try dir.folder("src/sub")
        try dir.file("src/sub/b.txt", contents: "b")
        try dir.file("src/Archive.zip") // taken

        let result = try await FileOperationQueue().enqueue(.compress([a, sub])).result()
        #expect(result.map(\.lastPathComponent) == ["Archive 2.zip"])

        let out = try dir.folder("out")
        #expect(try tool("/usr/bin/ditto", ["-x", "-k", result[0].path, out.path]) == 0)
        #expect(tree(out) == ["a.txt": "a", "sub": "/", "sub/b.txt": "b"])
        // The staging copies are gone, the originals stay.
        #expect(try fm.contentsOfDirectory(atPath: a.deletingLastPathComponent().path).sorted() == ["Archive 2.zip", "Archive.zip", "a.txt", "sub"])
    }

    @Test(arguments: Archive.Encryption.allCases)
    func encryptedArchiveOpensOnlyWithItsPassword(encryption: Archive.Encryption) async throws {
        let a = try dir.file("src/a.txt", contents: "secret")
        let sub = try dir.folder("src/sub")
        try dir.file("src/sub/žluť.txt", contents: "b")
        let password = #"p4ss "word" $x\"#

        let result = try await FileOperationQueue().enqueue(.compress([a, sub], password: password, encryption: encryption)).result()
        #expect(result.map(\.lastPathComponent) == ["Archive.zip"])

        // Another implementation than Extract's for ZipCrypto; macOS has no other for AES.
        func open(_ password: String, into out: URL) throws -> Int32 {
            switch encryption {
            case .aes256: try tool("/usr/bin/bsdtar", ["-x", "--passphrase", password, "-f", result[0].path, "-C", out.path])
            case .zipCrypto: try tool("/usr/bin/unzip", ["-P", password, result[0].path, "-d", out.path])
            }
        }
        #expect(try open("nope", into: dir.folder("wrong")) != 0)
        let out = try dir.folder("out")
        #expect(try open(password, into: out) == 0)
        #expect(tree(out) == ["a.txt": "secret", "sub": "/", "sub/žluť.txt": "b"])
        // Its entries really use the chosen encryption (99 = AES).
        #expect(try Data(contentsOf: result[0]).range(of: Data([0x63, 0x00])) != nil || encryption == .zipCrypto)
    }

    @Test(arguments: [String(repeating: "x", count: 81), "first\nsecond", "first\0second"])
    func rejectsPasswordsThatWouldBeTruncated(password: String) async throws {
        let a = try dir.file("src/a.txt")
        let job = await FileOperationQueue().enqueue(.compress([a], password: password))
        await #expect(throws: FileOperationError.self) { try await job.result() }
        #expect(try fm.contentsOfDirectory(atPath: dir.url.appending(path: "src").path) == ["a.txt"])
    }

    @Test func cancelRemovesPartialArchive() async throws {
        // Random data compresses slowly enough to cancel midway.
        var chunk = Data(count: 4 << 20)
        chunk.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let big = try dir.file("src/big.bin")
        let handle = try FileHandle(forWritingTo: big)
        for _ in 0..<32 { handle.write(chunk) }
        try handle.close()

        let archive = dir.url.appending(path: "src/big.bin.zip")
        let job = await FileOperationQueue().enqueue(.compress([big]))
        for _ in 0..<200 where !fm.fileExists(atPath: archive.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.result() }
        #expect(try fm.contentsOfDirectory(atPath: dir.url.appending(path: "src").path) == ["big.bin"])
    }

    // MARK: Extract

    @Test(arguments: [
        ("a.zip", "a"), ("a.b.ZIP", "a.b"), ("a.tar.gz", "a"), ("a.tgz", "a"), ("a.aar", "a"),
        ("a.gz", nil), ("zip", nil), (".zip", nil), ("a.txt", nil),
    ] as [(String, String?)])
    func archiveStem(name: String, expected: String?) {
        #expect(Archive.stem(of: name) == expected)
    }

    /// Answers password prompts with `answers` in turn, then cancels; records whether each was a retry.
    private actor Passwords {
        private var answers: [String]
        private(set) var retries: [Bool] = []
        init(_ answers: [String]) { self.answers = answers }

        func next(_ isRetry: Bool) -> String? {
            retries.append(isRetry)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }

    private func names(in folder: String) throws -> [String] {
        try fm.contentsOfDirectory(atPath: dir.url.appending(path: folder).path).sorted()
    }

    @Test func extractsASingleItemUnderAFreeName() async throws {
        let photos = try dir.folder("src/Photos")
        try dir.file("src/Photos/a.txt", contents: "a")
        // Looks like a wildcard to zipinfo.
        let zip = dir.url.appending(path: "src/[P]*.zip")
        #expect(try tool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", photos.path, zip.path]) == 0)

        let result = try await FileOperationQueue().enqueue(.extract([zip])).result()
        #expect(result.map(\.lastPathComponent) == ["Photos 2"])
        #expect(tree(result[0]) == ["a.txt": "a"])
        #expect(try names(in: "src") == ["Photos", "Photos 2", "[P]*.zip"])
    }

    @Test(arguments: ["zip", "tar.gz", "aar"])
    func extractsSeveralItemsIntoAFolder(ext: String) async throws {
        try dir.file("in/a.txt", contents: "a")
        try dir.file("in/sub/ž.txt", contents: "b")
        try dir.folder("out/Stuff") // taken
        let input = dir.url.appending(path: "in").path, archive = dir.url.appending(path: "out/Stuff.\(ext)")
        let status = switch ext {
        case "zip": try tool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", input, archive.path])
        case "aar": try tool("/usr/bin/aa", ["archive", "-d", input, "-o", archive.path])
        default: try tool("/usr/bin/bsdtar", ["-czf", archive.path, "-C", input, "a.txt", "sub"])
        }
        #expect(status == 0)
        let quarantine = "0081;00000000;Test;"
        #expect(setxattr(archive.path, "com.apple.quarantine", quarantine, quarantine.utf8.count, 0, 0) == 0)

        let result = try await FileOperationQueue().enqueue(.extract([archive])).result()
        #expect(result.map(\.lastPathComponent) == ["Stuff 2"])
        #expect(tree(result[0]) == ["a.txt": "a", "sub": "/", "sub/ž.txt": "b"])
        // Gatekeeper must still check what came from a downloaded archive.
        #expect(getxattr(result[0].appending(path: "a.txt").path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test(arguments: Archive.Encryption.allCases)
    func extractAsksForThePasswordUntilItIsRight(encryption: Archive.Encryption) async throws {
        let a = try dir.file("src/a.txt", contents: "secret")
        let b = try dir.file("src/b.txt", contents: "b")
        let queue = FileOperationQueue()
        let zip = try await queue.enqueue(.compress([a, b], password: "správné", encryption: encryption)).result()[0]

        let passwords = Passwords(["wrong", "správné"])
        let result = try await queue.enqueue(.extract([zip]), resolvePassword: { await passwords.next($1) }).result()
        #expect(await passwords.retries == [false, true])
        #expect(result.map(\.lastPathComponent) == ["Archive"])
        #expect(tree(result[0]) == ["a.txt": "secret", "b.txt": "b"])
    }

    @Test(arguments: ["secret", String(repeating: "deflated ", count: 200)]) // short contents are stored
    func passwordThatOnlyPassesZipCryptosCheckIsWrong(contents: String) async throws {
        let a = try dir.file("src/a.txt", contents: contents)
        let queue = FileOperationQueue()
        let zip = try await queue.enqueue(.compress([a], password: "right", encryption: .zipCrypto)).result()[0]
        // unzip exits with 82 when the one-byte check rejects a password; 1 in 256 passes it and fails the CRC.
        let lucky = try #require(try (0..<5000).lazy.map { "wrong\($0)" }.first { try tool("/usr/bin/unzip", ["-tqq", "-P", $0, zip.path]) != 82 })

        let passwords = Passwords([lucky, "right"])
        let result = try await queue.enqueue(.extract([zip]), resolvePassword: { await passwords.next($1) }).result()
        #expect(await passwords.retries == [false, true])
        #expect(try String(contentsOf: result[0], encoding: .utf8) == contents)
    }

    @Test func cancellingThePasswordKeepsEarlierArchivesOnly() async throws {
        let a = try dir.file("src/a.txt", contents: "a")
        let queue = FileOperationQueue()
        let plain = try await queue.enqueue(.compress([a])).result()[0]
        let locked = try await queue.enqueue(.compress([a], password: "x")).result()[0]

        let outcome = await queue.enqueue(.extract([plain, locked])).outcome()
        #expect(outcome.error is CancellationError)
        #expect(outcome.changes.map(\.to.lastPathComponent) == ["a 2.txt"])
        #expect(try names(in: "src") == ["a 2.txt", "a.txt", "a.txt 2.zip", "a.txt.zip"])
    }

    @Test func corruptDataFails() async throws {
        let a = try dir.file("src/a.txt", contents: "0123456789")
        let zip = dir.url.appending(path: "src/a.zip")
        #expect(try tool("/usr/bin/zip", ["-q", "-0", "-j", zip.path, a.path]) == 0)
        var data = try Data(contentsOf: zip)
        data[try #require(data.range(of: Data("0123456789".utf8))).lowerBound] = 0x78
        try data.write(to: zip)

        let job = await FileOperationQueue().enqueue(.extract([zip]))
        await #expect(throws: FileOperationError.archiveFailed("The archive is damaged.")) { try await job.result() }
        #expect(try names(in: "src") == ["a.txt", "a.zip"])
    }

    @Test func truncatedDirectoryFailsEvenWhenDittoCanReadTheFiles() async throws {
        let a = try dir.file("src/a.txt", contents: "a")
        let zip = dir.url.appending(path: "src/a.zip")
        #expect(try tool("/usr/bin/zip", ["-q", "-j", zip.path, a.path]) == 0)
        try Data(contentsOf: zip).dropLast(10).write(to: zip)

        let job = await FileOperationQueue().enqueue(.extract([zip]))
        await #expect(throws: FileOperationError.archiveFailed("The archive is damaged.")) { try await job.result() }
        #expect(try names(in: "src") == ["a.txt", "a.zip"])
    }

    @Test func unexpectedPasswordPromptDoesNotBlockTheQueue() async throws {
        let a = try dir.file("src/a.txt", contents: "a")
        let queue = FileOperationQueue()
        let zip = try await queue.enqueue(.compress([a], password: "x")).result()[0]
        let tar = dir.url.appending(path: "src/a.tar")
        try fm.moveItem(at: zip, to: tar)

        let job = await queue.enqueue(.extract([tar]))
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            job.cancel()
        }
        defer { timeout.cancel() }
        await #expect(throws: FileOperationError.self) { try await job.result() }
        #expect(try names(in: "src") == ["a.tar", "a.txt"])
    }

    @Test func preservesUserFilesNamedLikeMacMetadata() async throws {
        let a = try dir.file("src/__MACOSX", contents: "a")
        let b = try dir.file("src/b", contents: "b")
        let zip = dir.url.appending(path: "src/plain.zip")
        #expect(try tool("/usr/bin/zip", ["-q", "-j", zip.path, a.path, b.path]) == 0)
        let queue = FileOperationQueue()
        let plain = try await queue.enqueue(.extract([zip])).result()[0]
        #expect(try String(contentsOf: plain.appending(path: "__MACOSX"), encoding: .utf8) == "a")

        let folder = try dir.folder("in/__MACOSX")
        try dir.file("in/__MACOSX/document", contents: "c")
        let encrypted = try await queue.enqueue(.compress([folder], password: "x")).result()[0]
        let result = try await queue.enqueue(.extract([encrypted]), resolvePassword: { $1 ? nil : "x" }).result()
        #expect(tree(result[0]) == ["document": "c"])
    }

    @Test(arguments: Archive.Encryption.allCases)
    func namesLikePromptsAndLinksSurviveEncryption(encryption: Archive.Encryption) async throws {
        let folder = try dir.folder("src/wifi password: x")
        try dir.file("src/wifi password: x/passphrase: .txt", contents: "a")
        try fm.createSymbolicLink(atPath: folder.appending(path: "link").path, withDestinationPath: "./passphrase: .txt")
        let queue = FileOperationQueue()
        let zip = try await queue.enqueue(.compress([folder], password: "x", encryption: encryption)).result()[0]
        let result = try await queue.enqueue(.extract([zip]), resolvePassword: { $1 ? nil : "x" }).result()
        #expect(tree(result[0])["passphrase: .txt"] == "a")
        #expect(try fm.destinationOfSymbolicLink(atPath: result[0].appending(path: "link").path) == "./passphrase: .txt")
    }

    @Test(arguments: ["zip", "tar", "aar"])
    func damagedArchiveFailsLeavingNothing(ext: String) async throws {
        let archive = try dir.file("src/bad.\(ext)", contents: String(repeating: "not an archive ", count: 100))
        let job = await FileOperationQueue().enqueue(.extract([archive]))
        await #expect(throws: FileOperationError.self) { try await job.result() }
        #expect(try names(in: "src") == ["bad.\(ext)"])
    }

    @Test func extractsAReadOnlyFolder() async throws {
        let folder = try dir.folder("in/locked")
        try dir.file("in/locked/a.txt", contents: "a")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        try dir.folder("out")
        let archive = dir.url.appending(path: "out/x.tar")
        #expect(try tool("/usr/bin/bsdtar", ["-cf", archive.path, "-C", folder.deletingLastPathComponent().path, "locked"]) == 0)

        let result = try await FileOperationQueue().enqueue(.extract([archive])).result()
        #expect(tree(result[0]) == ["a.txt": "a"])
        #expect(try fm.attributesOfItem(atPath: result[0].path)[.posixPermissions] as? Int == 0o555)
        // Writable again, so the fixture can be removed.
        for url in [folder, result[0]] { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }
}
