import Foundation
import GitSightCore

enum FileDiffIntegrationTests {
    static func testDiffsShowWhatChangedLineByLine() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        let fileURL = repositoryURL.appendingPathComponent("notes.txt")
        try "one\ntwo\nthree\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "notes.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Notes"])
        try "one\n2\nthree\nfour\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["commit", "-am", "Edit notes"])
        let inspector = RepositoryInspector()
        let edit = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]

        let expected = [
            DiffLine(kind: .hunk, oldLine: nil, newLine: nil, text: "@@ -1,3 +1,4 @@"),
            DiffLine(kind: .context, oldLine: 1, newLine: 1, text: "one"),
            DiffLine(kind: .removed, oldLine: 2, newLine: nil, text: "two"),
            DiffLine(kind: .added, oldLine: nil, newLine: 2, text: "2"),
            DiffLine(kind: .context, oldLine: 3, newLine: 3, text: "three"),
            DiffLine(kind: .added, oldLine: nil, newLine: 4, text: "four")
        ]
        try expectEqual(try inspector.diff(of: "notes.txt", in: edit, repositoryURL: repositoryURL).lines, expected, "a commit's file diff is numbered on both sides")

        // A diff driver in the repository's own config would run a command just to show a diff.
        let markerURL = rootURL.appendingPathComponent("textconv-ran")
        try "*.txt diff=shout\n".write(to: repositoryURL.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["config", "diff.shout.textconv", "touch \(markerURL.path); cat"])
        try runGit(in: repositoryURL, ["config", "diff.external", "touch \(markerURL.path); true"])

        try "one\n2\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let uncommitted = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "notes.txt"), in: repositoryURL)
        try expectEqual(uncommitted.lines.filter { $0.kind == .removed }.map(\.text), ["three", "four"], "an uncommitted edit is diffed against HEAD")
        try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "showing a diff never runs the repository's diff programs")

        try "draft\n".write(to: repositoryURL.appendingPathComponent("draft.md"), atomically: true, encoding: .utf8)
        let untracked = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "?", path: "draft.md"), in: repositoryURL)
        try expectEqual(untracked.lines.filter { $0.kind != .hunk }, [DiffLine(kind: .added, oldLine: nil, newLine: 1, text: "draft")], "an untracked file is all new")

        try runGit(in: repositoryURL, ["stash", "push", "--include-untracked", "-m", "parked"])
        let stash = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "stash@{0}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try expectEqual(try inspector.stashDiff(of: CommitFileSnapshot(status: "M", path: "notes.txt"), stash: stash, in: repositoryURL).lines.filter { $0.kind == .removed }.map(\.text), ["three", "four"], "a stashed edit is diffed against the commit it was stashed on")
        try expectEqual(try inspector.stashDiff(of: CommitFileSnapshot(status: "A", path: "draft.md"), stash: stash, in: repositoryURL).lines.filter { $0.kind == .added }.map(\.text), ["draft"], "an untracked file in a stash is all new")
        try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "a stash diff never runs the repository's diff programs")

        try Data([0, 1, 2, 0, 255]).write(to: repositoryURL.appendingPathComponent("blob.bin"))
        try runGit(in: repositoryURL, ["add", "blob.bin"])
        try runGit(in: repositoryURL, ["commit", "-m", "Binary"])
        let binary = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
        try expectEqual(try inspector.diff(of: "blob.bin", in: binary, repositoryURL: repositoryURL).isBinary, true, "a binary file is reported as binary")

        try (1...6000).map { "line \($0)" }.joined(separator: "\n").write(to: repositoryURL.appendingPathComponent("huge.txt"), atomically: true, encoding: .utf8)
        let huge = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "?", path: "huge.txt"), in: repositoryURL)
        try expectEqual(huge.lines.count, 5000, "a huge diff is cut at the limit")
        try expectEqual(huge.isTruncated, true, "a cut diff says so")
    }

    /// A diff is read no further than a side pane can use, whatever its lines are like: a minified file or a
    /// database dump has few of them, each huge.
    static func testAHugeDiffIsReadOnlySoFar() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            let inspector = RepositoryInspector()
            let fileURL = repositoryURL.appendingPathComponent("dump.sql")
            func write(_ letter: String) throws {
                try Array(repeating: String(repeating: letter, count: 1_000_000), count: 12).joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            }
            func check(_ diff: FileDiff, _ what: String) throws {
                try expectEqual(diff.isTruncated, true, "\(what) says it was cut")
                try expectEqual(diff.lines.reduce(0) { $0 + $1.text.utf8.count } <= 5_000_000, true, "\(what) holds at most 5 MB")
                try expectEqual(diff.lines.contains { $0.text.utf8.count == 1_000_000 }, true, "\(what) shows what was read")
            }
            let untracked = CommitFileSnapshot(status: "?", path: "dump.sql")
            try write("a")
            try check(try inspector.uncommittedDiff(of: untracked, in: repositoryURL), "an untracked file's diff")
            try runGit(in: repositoryURL, ["add", "dump.sql"])
            try runGit(in: repositoryURL, ["commit", "-m", "Dump"])
            try check(try inspector.diff(of: "dump.sql", in: inspector.history(of: ["HEAD"], in: repositoryURL)[0], repositoryURL: repositoryURL), "a commit's diff")
            try write("b")
            try check(try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "dump.sql"), in: repositoryURL), "an edited file's diff")

            // The 5 MB hold what is shown, not what the file has: its one line, "@@ -0,0 +1 @@", a "+" and two line ends.
            func new(_ data: Data) throws -> FileDiff {
                try data.write(to: repositoryURL.appendingPathComponent("new.txt"))
                return try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "?", path: "new.txt"), in: repositoryURL)
            }
            for (length, isShown) in [(4_999_984, true), (4_999_985, false), (4_999_999, false)] {
                let diff = try new(Data(repeating: UInt8(ascii: "a"), count: length))
                try expectEqual(diff.lines.last?.text.utf8.count, isShown ? length : nil, "a line of \(length) bytes is \(isShown ? "shown" : "left out")")
                try expectEqual(diff.isTruncated, !isShown, "and the diff says whether it is all there")
            }
            // Read only as far as it is shown, so the header counts the lines under it.
            let blank = try new(Data(repeating: UInt8(ascii: "\n"), count: 4_999_999))
            try expectEqual(blank.lines.count, 5000, "millions of empty lines are cut at the limit")
            try expectEqual(blank.lines.first?.text, "@@ -0,0 +1,4999 @@", "and the rest is not counted")
            try expectEqual(blank.isTruncated, true, "and the diff says there is more")
        }
    }

    /// A run of changes with no room left for a line of it is left out, header and all.
    static func testADiffCutAtItsLimitEndsWithALine() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            let fileURL = repositoryURL.appendingPathComponent("long.txt")
            func write(_ lines: [String]) throws { try (lines.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8) }
            let lines = (1...100).map { "line \($0)" }
            try write(lines)
            try runGit(in: repositoryURL, ["add", "long.txt"])
            try runGit(in: repositoryURL, ["commit", "-m", "Long"])
            // The first run takes 4999 rows: its header, the new lines and three around them. The second starts at the 5000th.
            try write((1...4995).map { "new \($0)" } + lines.prefix(49) + ["edited"] + lines.dropFirst(50))
            let diff = try RepositoryInspector().uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "long.txt"), in: repositoryURL)
            try expectEqual(diff.lines.last, DiffLine(kind: .context, oldLine: 3, newLine: 4998, text: "line 3"), "the diff ends with a line of the first run")
            try expectEqual(diff.lines.count, 4999, "which is whole")
            try expectEqual(diff.isTruncated, true, "and the diff says there is more")

            // git's note that the file has no final newline is no line of it.
            for (count, isCut) in [(4999, false), (5000, true)] {
                try (1...count).map { "\($0)" }.joined(separator: "\n").write(to: repositoryURL.appendingPathComponent("\(count).txt"), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["add", "\(count).txt"])
                let new = try RepositoryInspector().uncommittedDiff(of: CommitFileSnapshot(status: "A", path: "\(count).txt"), in: repositoryURL)
                try expectEqual(new.lines.last?.text, "4999", "a header and 4999 lines fit")
                try expectEqual(new.isTruncated, isCut, "of \(count) lines, \(isCut ? "one is" : "none is") left out")
            }
        }
    }

    /// A diff cut for its size ends with a whole line; what was read of the next one is not shown as if it were all.
    static func testACutDiffShowsWholeLinesOnly() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            let inspector = RepositoryInspector()
            // Two bytes a letter, with one byte before them or none, so a cut falls inside a letter one way or the other.
            let long = String(repeating: "\u{E9}", count: 3_000_000)
            func check(_ diff: FileDiff, _ lines: [String], _ what: String) throws {
                try expectEqual(diff.lines.map { $0.text.prefix(80) }, lines.map { $0.prefix(80) }, "\(what) ends with its last whole line")
                try expectEqual(diff.isTruncated, true, "\(what) says there is more")
            }
            for (name, text) in [("even.txt", long), ("odd.txt", "a" + long)] {
                func write(_ text: String) throws { try text.write(to: repositoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8) }
                let untracked = CommitFileSnapshot(status: "?", path: name)
                try write("short\n\(text)\n")
                try check(try inspector.uncommittedDiff(of: untracked, in: repositoryURL), ["@@ -0,0 +1 @@", "short"], "a new file's diff")
                try write(text)
                try check(try inspector.uncommittedDiff(of: untracked, in: repositoryURL), [], "a new file of one line")
                try runGit(in: repositoryURL, ["add", name])
                try runGit(in: repositoryURL, ["commit", "-m", "Long"])
                try check(try inspector.diff(of: name, in: inspector.history(of: ["HEAD"], in: repositoryURL)[0], repositoryURL: repositoryURL), [], "a commit of one line")
                try write("short\n\(text)")
                try runGit(in: repositoryURL, ["commit", "-am", "Short first"])
                try write("other\n\(text)!\n")
                try check(try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: name), in: repositoryURL), ["@@ -1,2 +1,2 @@", "short"], "an edited file's diff")
            }
        }
    }

    /// An untracked file is read by the app itself, so its name means nothing to git, and its diff is the one git prints.
    static func testAnUntrackedFileIsAllNew() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            let inspector = RepositoryInspector()
            func diff(_ path: String) throws -> FileDiff {
                try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "?", path: path), in: repositoryURL)
            }
            func added(_ header: String, _ lines: [String]) -> FileDiff {
                FileDiff(lines: [DiffLine(kind: .hunk, oldLine: nil, newLine: nil, text: header)] + lines.enumerated().map {
                    DiffLine(kind: .added, oldLine: nil, newLine: $0.offset + 1, text: $0.element)
                })
            }
            let block = Data(repeating: UInt8(ascii: "a"), count: 7999)
            for (name, content, expected) in [
                ("two.txt", Data("one\ntwo\n".utf8), added("@@ -0,0 +1,2 @@", ["one", "two"])),
                ("one.txt", Data("one\n".utf8), added("@@ -0,0 +1 @@", ["one"])),
                ("last.txt", Data("one\n\ntwo".utf8), added("@@ -0,0 +1,3 @@", ["one", "", "two"])),
                ("windows.txt", Data("one\r\ntwo\r\n".utf8), added("@@ -0,0 +1,2 @@", ["one", "two"])),
                ("empty.txt", Data(), FileDiff(lines: [])),
                ("binary", block + [0], FileDiff(lines: [], isBinary: true)),
                ("text", block + Data("b\0".utf8), added("@@ -0,0 +1 @@", [String(decoding: block, as: UTF8.self) + "b\0"])),
                ("-", Data("a dash\n".utf8), added("@@ -0,0 +1 @@", ["a dash"]))
            ] {
                try content.write(to: repositoryURL.appendingPathComponent(name))
                try expectEqual(try diff(name), expected, "the diff of \(name)")
            }
            try FileManager.default.createSymbolicLink(atPath: repositoryURL.appendingPathComponent("link").path, withDestinationPath: "over/there")
            try expectEqual(try diff("link"), added("@@ -0,0 +1 @@", ["over/there"]), "a link is the path it holds, as git stores it")

            // Neither has lines: a repository inside this one, which git compared with the file "null" in it, and a pipe.
            let nestedURL = repositoryURL.appendingPathComponent("nested")
            try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
            try runGit(in: nestedURL, ["init"])
            try "inside\n".write(to: nestedURL.appendingPathComponent("null"), atomically: true, encoding: .utf8)
            try expectEqual(mkfifo(repositoryURL.appendingPathComponent("pipe").path, 0o600), 0, "the fixture has a pipe")
            for name in ["nested/", "pipe"] {
                let start = Date()
                try expectEqual((try? diff(name))?.lines, nil, "\(name) has no diff")
                try expectEqual(Date().timeIntervalSince(start) < 10, true, "and nothing waits for \(name)")
            }
        }
    }

    /// Files as they come: Windows line endings, no final newline, names that look like globs,
    /// a root commit under log.showRoot=false, a nested repository nobody added.
    static func testDiffsReadAnyFileAsGitStoresIt() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["config", "log.showRoot", "false"])
        func write(_ text: String, _ name: String) throws {
            try text.write(to: repositoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("one\r\ntwo\r\n", "windows.txt")
        try write("x", "last.txt")
        try write((1...20).map { "line \($0)" }.joined(separator: "\n") + "\n", "long.txt")
        try write("star\n", "a*.txt")
        try write("abc\n", "abc.txt")
        try runGit(in: repositoryURL, ["add", "."])
        try runGit(in: repositoryURL, ["commit", "-m", "Root"])
        let inspector = RepositoryInspector()
        let root = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
        try expectEqual(try inspector.diff(of: "last.txt", in: root, repositoryURL: repositoryURL).lines.map(\.text), ["@@ -0,0 +1 @@", "x"], "a root commit shows its files as new, whatever log.showRoot says")

        try write("star, edited\n", "a*.txt")
        try write("abc, edited\n", "abc.txt")
        try runGit(in: repositoryURL, ["commit", "-am", "Edit both"])
        let edit = try inspector.history(of: ["HEAD"], in: repositoryURL)[0]
        try expectEqual(try inspector.diff(of: "a*.txt", in: edit, repositoryURL: repositoryURL).lines.filter { $0.kind == .added }.map(\.text), ["star, edited"], "a file named like a glob shows only itself")
        try write("star, again\n", "a*.txt")
        try write("abc, again\n", "abc.txt")
        try expectEqual(try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "a*.txt"), in: repositoryURL).lines.filter { $0.kind == .added }.map(\.text), ["star, again"], "an uncommitted file named like a glob shows only itself")

        try write("one\r\n2\r\n", "windows.txt")
        try expectEqual(try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "windows.txt"), in: repositoryURL).lines.map(\.text), ["@@ -1,2 +1,2 @@", "one", "two", "2"], "Windows line endings split into lines like any others")

        try write("y", "last.txt")
        try expectEqual(try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "last.txt"), in: repositoryURL).lines, [
            DiffLine(kind: .hunk, oldLine: nil, newLine: nil, text: "@@ -1 +1 @@"),
            DiffLine(kind: .removed, oldLine: 1, newLine: nil, text: "x"),
            DiffLine(kind: .added, oldLine: nil, newLine: 1, text: "y")
        ], "a file without a final newline: one-line ranges, and git's note about it left out")

        try write((1...20).map { $0 == 2 ? "changed 2" : $0 == 19 ? "changed 19" : "line \($0)" }.joined(separator: "\n") + "\n", "long.txt")
        let long = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "long.txt"), in: repositoryURL).lines
        try expectEqual(long.filter { $0.kind == .added }.map(\.newLine), [2, 19], "each run of changes is numbered from its own start")

        try write("\u{301}accent\n", "abc.txt")
        try expectEqual(try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "abc.txt"), in: repositoryURL).lines.filter { $0.kind == .added }.map(\.text), ["\u{301}accent"], "a line that starts with a combining mark is still an added line")

        let nestedURL = repositoryURL.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try runGit(in: nestedURL, ["init", "-b", "main"])
        var nestedFailed = false
        do {
            _ = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "?", path: "nested/"), in: repositoryURL)
        } catch {
            nestedFailed = true
        }
        try expectEqual(nestedFailed, true, "a nested repository has no diff, and the pane says it could not read one")
    }
}
