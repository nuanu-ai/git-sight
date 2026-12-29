import Foundation
import GitSightCore

/// git tells names apart by their bytes. Swift's text joins an accent to the character before it, even a slash,
/// and takes an accented letter written two ways for one letter, so a name read as text can hide or stand for another.
enum NameIntegrationTests {
    /// "é" as one character, and as an "e" with an accent after it.
    private static let (composed, decomposed) = ("\u{E9}", "e\u{301}")
    /// A legal name whose first character is an accent.
    private static let accented = "\u{301}x"

    static func testABranchNamedWithALeadingAccentIsRead() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
            let fileURL = repositoryURL.appendingPathComponent("tracked.txt")
            func edit(_ text: String) throws { try "\(text)\n".write(to: fileURL, atomically: true, encoding: .utf8) }
            try edit("start")
            try runGit(in: repositoryURL, ["add", "."])
            try runGit(in: repositoryURL, ["commit", "-m", "Start"])
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(accented)", "HEAD"])
            try runGit(in: repositoryURL, ["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/\(accented)"])
            try edit("on main")
            try runGit(in: repositoryURL, ["stash", "push", "-m", "\(accented) said"])
            try runGit(in: repositoryURL, ["switch", "-c", accented])
            try edit("work")
            try runGit(in: repositoryURL, ["commit", "-am", "Work"])
            try edit("more")
            try runGit(in: repositoryURL, ["stash"])

            let inspector = RepositoryInspector()
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            try expectEqual(snapshot.branches.map { "\(spelled($0.name)) \($0.isBase)" }, ["main false", "<301>x true"], "the branch is listed, and is the server's default")
            try expectEqual(snapshot.currentBranch.map(spelled), "<301>x", "it is the one checked out")
            try expectEqual(snapshot.baseBranch.map(spelled), "<301>x", "the base goes by its name on the server")
            try expectEqual(snapshot.stashes.map { "\($0.branch.map(spelled) ?? "none"): \($0.text.map(spelled) ?? "none")" }, ["<301>x: none", "main: <301>x said"], "each stash belongs to its branch")

            // main follows it on this Mac, so its commit is in main's graph, marked as one the server lacks.
            try runGit(in: repositoryURL, ["switch", "main"])
            try runGit(in: repositoryURL, ["config", "branch.main.remote", "."])
            try runGit(in: repositoryURL, ["config", "branch.main.merge", "refs/heads/\(accented)"])
            let work = try inspector.repositoryHistory(in: repositoryURL, everyBranch: false).first { $0.subject == "Work" }
            try expectEqual(work?.refs.map { spelled($0.name) }, ["<301>x"], "the graph names it")
            try expectEqual(work?.isUnpushed, true, "and marks its commit")

            try runGit(in: repositoryURL, ["worktree", "add", rootURL.appendingPathComponent("linked").path, accented])
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).worktrees.map { $0.branch.map(spelled) }, ["main", "<301>x"], "a worktree on it says so")

            var refused = false
            do { _ = try inspector.history(in: repositoryURL, revisions: ["refs/\(accented)/../heads/main", "main"]) } catch { refused = "\(error)".contains("Unexpected") }
            try expectEqual(refused, true, "a reference with such a name is still checked for an expression")
        }
    }

    static func testBranchesThatLookAlikeStayApart() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            // Names go straight into git's files: one given to a program as an argument is rewritten on the way.
            func write(_ text: String, _ path: String) throws { try text.write(to: repositoryURL.appendingPathComponent(".git/\(path)"), atomically: true, encoding: .utf8) }
            func commit(_ name: String, day: Int) throws -> String {
                try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["add", "."])
                try runGit(in: repositoryURL, ["commit", "-m", name], environment: ["GIT_COMMITTER_DATE": "2026-01-0\(day)T12:00:00Z"])
                return try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "HEAD"])
            }
            let start = try commit("start", day: 1)
            let later = try commit("later", day: 2)
            try runGit(in: repositoryURL, ["switch", "--detach", start])
            let work = try commit("work", day: 3)
            try runGit(in: repositoryURL, ["switch", "--detach", start])
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            let config = try String(contentsOf: repositoryURL.appendingPathComponent(".git/config"), encoding: .utf8)
            try write(config + "[branch \"\(composed)\"]\n\tremote = origin\n\tmerge = refs/heads/main\n", "config")
            // Packed, as a clone brings them: a Mac's disk takes the two names for one file.
            try FileManager.default.removeItem(at: repositoryURL.appendingPathComponent(".git/refs/heads/main"))
            try write([
                "\(start) refs/heads/\(composed)", "\(work) refs/heads/\(decomposed)", "\(later) refs/heads/main",
                "\(start) refs/remotes/origin/\(composed)", "\(work) refs/remotes/origin/\(decomposed)", "\(later) refs/remotes/origin/main"
            ].map { $0 + "\n" }.joined(), "packed-refs")
            try write("ref: refs/heads/\(decomposed)\n", "HEAD")
            try runGit(in: repositoryURL, ["reset", "--hard"])
            try "edit\n".write(to: repositoryURL.appendingPathComponent("start.txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["stash"])
            try write("ref: refs/heads/\(composed)\n", "HEAD")
            try runGit(in: repositoryURL, ["reset", "--hard"])

            let inspector = RepositoryInspector()
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            try expectEqual(
                snapshot.branches.map { "\(spelled($0.name)): \($0.unmergedCommits) unmerged, \($0.hasWorktree ? "checked out" : "not checked out")" },
                ["e<301>: 1 unmerged, not checked out", "main: 0 unmerged, not checked out", "<e9>: 0 unmerged, checked out"], "each branch has its own work"
            )
            try expectEqual(snapshot.behind, 1, "the repository is as far behind as the branch it is on")
            try expectEqual(snapshot.worktrees.map(\.behind), [1], "and so is its worktree")
            try expectEqual(snapshot.lastActivity, ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z"), "which was last active at that branch's commit")
            func places(_ snapshot: RepositorySnapshot) -> [String] {
                snapshot.places.map { "\($0.branchName.map(spelled) ?? "none"): \($0.pieces.map { "\($0.kind)" }.joined(separator: ", "))\($0.isKept ? ", kept" : "")" }
            }
            try expectEqual(places(snapshot), ["<e9>: ", "e<301>: unmerged, stash"], "work is listed under the branch it is on")

            let mark = KeptBranch(repository: repositoryURL, branch: decomposed, tip: work)
            try expectEqual(places(snapshot.keeping([mark])), ["<e9>: ", "e<301>: stash, kept"], "keeping one does not keep the other")
            try expectEqual(mark.lapses(in: snapshot), false, "and where the other is does not end it")
            try expectEqual(Set([mark, KeptBranch(repository: repositoryURL, branch: composed, tip: work)]).count, 2, "both can be kept")
            let history = try inspector.repositoryHistory(in: repositoryURL)
            try expectEqual(CommitGraph.ownCommits(from: work, base: "refs/heads/\(composed)", in: history), [work], "one's commits are not the other's")

            try FileManager.default.createDirectory(at: repositoryURL.appendingPathComponent(".git/refs/remotes/origin"), withIntermediateDirectories: true)
            try write("ref: refs/remotes/origin/\(composed)\n", "refs/remotes/origin/HEAD")
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).branches.filter(\.isBase).map { spelled($0.name) }, ["<e9>"], "only one is the server's default")
        }
    }

    static func testFilesThatLookAlikeStayApart() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
            func commit(_ files: [String], on parent: String?, _ subject: String) throws -> String {
                try self.commit(files.map { ("\($0).txt", Data("text\n".utf8)) }, on: parent.map { [$0] } ?? [], subject, in: repositoryURL, rootURL)
            }
            let start = try commit(["start"], on: nil, "Start")
            let attempt = try commit([decomposed, "start"], on: start, "Attempt")
            let main = try commit(["start", composed], on: start, "Another file")
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            for (name, commit) in [("main", main), ("attempt", attempt)] {
                try runGit(in: repositoryURL, ["update-ref", "refs/heads/\(name)", commit])
                try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(name)", commit])
            }
            let inspector = RepositoryInspector()
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).branches.map { "\($0.name) \($0.unmergedCommits)" }, ["attempt 1", "main 0"], "a file main got does not pass for the branch's")

            let both = try commit([decomposed, "start", composed], on: nil, "Both")
            let files = try inspector.changedFiles(in: repositoryURL, commit: inspector.history(in: repositoryURL, revisions: [both])[0])
            try expectEqual(files.map { spelled($0.path) }, ["e<301>.txt", "start.txt", "<e9>.txt"], "a commit lists both files")
            try expectEqual(files[0] == files[2], false, "and picking one does not pick the other")
        }
    }

    /// git on a Mac rewrites the names given to it as "é" in one character, and would answer for that file instead.
    static func testAFileIsReadUnderTheNameGitHasForIt() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
            // In the user's config, as advice for a Mac has it, the setting reaches calls that start before the repository's is read.
            let homeURL = rootURL.appendingPathComponent("home")
            try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
            try "[core]\n\tprecomposeunicode = true\n".write(to: homeURL.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
            let home = ProcessInfo.processInfo.environment["HOME"]
            setenv("HOME", homeURL.path, 1)
            defer { if let home { setenv("HOME", home, 1) } else { unsetenv("HOME") } }
            try runGit(in: repositoryURL, ["config", "core.precomposeunicode", "true"])
            func commit(_ files: [(String, Data)], on parents: [String], _ subject: String) throws -> CommitSnapshot {
                let hash = try self.commit(files, on: parents, subject, in: repositoryURL, rootURL)
                return CommitSnapshot(fullHash: hash, shortHash: "", subject: subject, author: "", date: Date(), parents: parents, refs: [])
            }
            func text(_ text: String) -> Data { Data("\(text)\n".utf8) }
            let picture = { (size: Int) in ImageDiffIntegrationTests.picture(size, 1) }
            func files(_ one: String, _ size: Int, _ other: String, _ otherSize: Int) -> [(String, Data)] {
                [("\(decomposed).png", picture(size)), ("\(decomposed).txt", text(one)), ("\(composed).png", picture(otherSize)), ("\(composed).txt", text(other))]
            }
            let before = try commit(files("one", 1, "other", 2), on: [], "Before")
            let after = try commit(files("one, edited", 3, "other, edited", 4), on: [before.fullHash], "After")
            let untracked = try commit(files("one, new", 5, "other, new", 6), on: [], "Untracked")
            let staged = try commit(files("one", 1, "other", 2), on: [before.fullHash], "Staged")
            let stash = try commit(files("one", 1, "other", 2), on: [before.fullHash, staged.fullHash, untracked.fullHash], "Stash")

            let inspector = RepositoryInspector()
            for (name, was, now, new, sizes) in [(decomposed, "one", "one, edited", "one, new", (1, 3, 5)), (composed, "other", "other, edited", "other, new", (2, 4, 6))] {
                let diff = try inspector.diff(of: "\(name).txt", in: after, repositoryURL: repositoryURL)
                try expectEqual(diff.lines.dropFirst().map(\.text), [was, now], "the diff of \(spelled(name)).txt is its own")
                let shown = try inspector.diff(of: "\(name).png", in: after, repositoryURL: repositoryURL)
                try expectEqual(ImageDiffIntegrationTests.describe(shown), "\(sizes.0)x1 -> \(sizes.1)x1", "and so is the picture \(spelled(name)).png")
                let stashed = try ["txt", "png"].map { try inspector.stashDiff(of: CommitFileSnapshot(status: "A", path: "\(name).\($0)"), stash: stash.fullHash, in: repositoryURL) }
                try expectEqual(stashed[0].lines.dropFirst().map(\.text), [new], "a stash shows \(spelled(name)).txt as it saved it")
                try expectEqual(ImageDiffIntegrationTests.describe(stashed[1]), "none -> \(sizes.2)x1", "and \(spelled(name)).png")
            }
            // Of a stash's untracked files, only one of the two names may be there.
            let lone = try commit([("\(decomposed).txt", text("alone"))], on: [], "Lone")
            let loneStash = try commit([("start.txt", text("start"))], on: [before.fullHash, staged.fullHash, lone.fullHash], "Stash")
            let alone = try inspector.stashDiff(of: CommitFileSnapshot(status: "A", path: "\(decomposed).txt"), stash: loneStash.fullHash, in: repositoryURL)
            try expectEqual(alone.lines.dropFirst().map(\.text), ["alone"], "a file the stash alone has is found")
        }
    }

    /// The squash check asks git about a branch's own files. Of a name git rewrites it would hear that neither side has
    /// the file, and call a branch merged that is not.
    static func testABranchIsMergedOnlyWithItsOwnFile() throws {
        // A long base is read branch by branch, a short one for all of them at once.
        for busy in [0, 5001] {
            try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
                try runGit(in: repositoryURL, ["config", "core.precomposeunicode", "true"])
                func commit(_ work: String?, _ start: String, on parents: [String], _ subject: String) throws -> String {
                    try self.commit((work.map { [("\(decomposed).txt", Data($0.utf8))] } ?? []) + [("start.txt", Data(start.utf8))], on: parents, subject, in: repositoryURL, rootURL)
                }
                let start = try commit(nil, "start", on: [], "Start")
                // The branches leave a side branch that main merged whole, so main's tip is what tells.
                let side = try commit(nil, "side", on: [start], "Side")
                let open = try commit("open", "side", on: [side], "Open")
                let squashed = try commit("squashed", "side", on: [side], "Squashed")
                let merge = try commit(nil, "side", on: [start, side], "Merge side")
                let taken = try commit("squashed", "side", on: [merge], "Take squashed")
                var main = taken
                if busy > 0 {
                    // main edits the file again, so only its history tells.
                    main = try commit("edited", "side", on: [taken], "Edit")
                    let stream = rootURL.appendingPathComponent("busy.stream")
                    try (0..<busy).map { number in
                        "commit refs/heads/busy\ncommitter Test User <test@example.com> \(1_600_000_000 + number) +0000\ndata 4\nbusy\n" + (number == 0 ? "from \(main)\n" : "") + "\n"
                    }.joined().write(to: stream, atomically: true, encoding: .utf8)
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                    process.arguments = ["fast-import", "--quiet"]
                    process.currentDirectoryURL = repositoryURL
                    process.standardInput = try FileHandle(forReadingFrom: stream)
                    try process.run()
                    process.waitUntilExit()
                    main = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "refs/heads/busy"])
                    try runGit(in: repositoryURL, ["update-ref", "-d", "refs/heads/busy"])
                }
                try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
                for (name, commit) in [("main", main), ("open", open), ("squashed", squashed)] {
                    try runGit(in: repositoryURL, ["update-ref", "refs/heads/\(name)", commit])
                    try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(name)", commit])
                }
                try expectEqual(
                    try RepositoryInspector().inspect(repositoryAt: repositoryURL).branches.map { "\($0.name) \($0.unmergedCommits) \($0.merged.map { "\($0)" } ?? "-")" },
                    ["main 0 -", "open 1 -", "squashed 0 sameChanges"], "\(busy) commits later, the branch main took is merged and the other is not"
                )
            }
        }
    }

    /// A file that came from Linux keeps the name git has for it, and an edit of it is found under that name.
    static func testAnEditedFileIsComparedUnderTheNameGitHasForIt() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
            let file = "\(decomposed).txt"
            let start = try commit([(file, Data("one\n".utf8))], on: [], "Start", in: repositoryURL, rootURL)
            try runGit(in: repositoryURL, ["update-ref", "refs/heads/main", start])
            try runGit(in: repositoryURL, ["reset", "--hard"])
            try "two\n".write(to: repositoryURL.appendingPathComponent(file), atomically: false, encoding: .utf8)

            let inspector = RepositoryInspector()
            let edited = try inspector.uncommittedFiles(in: repositoryURL).first { $0.status == "M" }
            try expectEqual(edited.map { spelled($0.path) }, "e<301>.txt", "the edit is listed")
            let diff = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: file), in: repositoryURL)
            try expectEqual(diff.lines.dropFirst().map(\.text), ["one", "two"], "and its lines are compared")
        }
    }

    /// An app may write a name decomposed where git keeps it composed. That is one file to git on a Mac, and not a new one.
    static func testAFileTheDiskNamesOtherwiseIsNotNew() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            // Opened by path: Foundation picks a spelling of its own.
            let file = open(repositoryURL.path + "/\(decomposed).txt", O_CREAT | O_WRONLY, 0o644)
            try expectEqual(file >= 0, true, "the fixture has a file")
            close(file)
            try runGit(in: repositoryURL, ["add", "."])
            try runGit(in: repositoryURL, ["commit", "-m", "File"])
            let tracked = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["-c", "core.quotePath=false", "ls-files"])
            try expectEqual(spelled(tracked), "<e9>.txt", "git keeps the name composed")
            try expectEqual(try RepositoryInspector().uncommittedFiles(in: repositoryURL).map { spelled($0.path) }, [], "nothing is uncommitted")
        }
    }

    /// A branch that came from Linux keeps its name, packed or in a file of its own, though git on a Mac would look for
    /// another. Without a server its commits are counted by that name.
    static func testABranchIsReadUnderTheNameGitHasForIt() throws {
        for isPacked in [true, false] {
            try GitSafetyIntegrationTests.withRepository { repositoryURL, rootURL in
                func write(_ text: String, _ path: String) throws { try text.write(to: repositoryURL.appendingPathComponent(".git/\(path)"), atomically: false, encoding: .utf8) }
                try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Start"])
                let start = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "HEAD"])
                let work = try commit([("work.txt", Data("work\n".utf8))], on: [start], "Work", in: repositoryURL, rootURL)
                let ref = "refs/heads/\(decomposed)"
                try isPacked ? write("\(work) \(ref)\n", "packed-refs") : write("\(work)\n", ref)
                let linkedURL = rootURL.appendingPathComponent("linked")
                try runGit(in: repositoryURL, ["worktree", "add", "--detach", linkedURL.path, work])
                try write("ref: \(ref)\n", "worktrees/linked/HEAD")

                let inspector = RepositoryInspector()
                let what = isPacked ? "packed" : "in its own file"
                let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
                try expectEqual(snapshot.branches.map { "\(spelled($0.name)) \($0.unpushedCommits) \($0.hasWorktree)" }, ["e<301> 2 true", "main 1 true"], "\(what), the branch is listed with its commits and worktree")
                let graph = try inspector.repositoryHistory(in: repositoryURL, everyBranch: false)
                try expectEqual(graph.map { "\($0.subject): \($0.refs.map { spelled($0.name) }.joined(separator: " "))" }, ["Work: e<301>", "Start: main"], "\(what), the graph of checked-out branches draws it")
                try expectEqual(try inspector.history(in: repositoryURL, revisions: [ref]).map(\.subject), ["Work", "Start"], "\(what), its own history is read")

                try write("ref: \(ref)\n", "HEAD")
                try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).currentBranch.map(spelled), "e<301>", "\(what), it is the current branch where it is checked out")
            }
        }
    }

    /// Some disks, an older Mac's among them, hand names back decomposed whatever they were given. git's setting is there
    /// for them: a branch file listed by its name on the disk would not be the branch HEAD names.
    static func testABranchOnADiskThatRewritesNamesIsStillCurrent() throws {
        try GitSafetyIntegrationTests.withRepository { _, rootURL in
            func hdiutil(_ arguments: [String]) throws {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                process.arguments = arguments
                process.standardOutput = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                try expectEqual(process.terminationStatus, 0, "hdiutil \(arguments[0]) works")
            }
            let (imageURL, diskURL) = (rootURL.appendingPathComponent("disk.dmg"), rootURL.appendingPathComponent("disk"))
            try FileManager.default.createDirectory(at: diskURL, withIntermediateDirectories: true)
            try hdiutil(["create", "-quiet", "-size", "20m", "-fs", "HFS+", "-volname", "GitSightTests", imageURL.path])
            try hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", diskURL.path, imageURL.path])
            defer { try? hdiutil(["detach", "-quiet", "-force", diskURL.path]) }
            let repositoryURL = diskURL.appendingPathComponent("repository")
            try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
            for arguments in [["init", "-b", "main"], ["config", "user.name", "Test User"], ["config", "user.email", "test@example.com"], ["commit", "--allow-empty", "-m", "Start"], ["switch", "-c", composed]] {
                try runGit(in: repositoryURL, arguments)
            }

            let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
            try expectEqual(snapshot.currentBranch.map(spelled), "<e9>", "the branch checked out is known")
            try expectEqual(snapshot.branches.map { "\(spelled($0.name)) \($0.hasWorktree)" }, ["main false", "<e9> true"], "and is the one listed")
            let refs = try RepositoryInspector().repositoryHistory(in: repositoryURL, everyBranch: false).first?.refs.map { "\(spelled($0.name)) \($0.isHead)" }
            try expectEqual(refs, ["<e9> true", "main false"], "and the graph marks it")
        }
    }

    // MARK: - Fixtures

    /// A commit of `files`, given in git's order. Its tree is written as it is: a Mac's disk cannot hold two names that
    /// look alike, and git would rewrite them.
    private static func commit(_ files: [(name: String, content: Data)], on parents: [String], _ subject: String, in repositoryURL: URL, _ rootURL: URL) throws -> String {
        let objectURL = rootURL.appendingPathComponent("object")
        func object(_ type: String, _ data: Data) throws -> String {
            try data.write(to: objectURL)
            return try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["hash-object", "-t", type, "-w", objectURL.path])
        }
        let tree = try files.reduce(into: Data()) { tree, file in
            let blob = try object("blob", file.content)
            tree += Data("100644 \(file.name)\0".utf8) + Data(stride(from: 0, to: blob.count, by: 2).map { UInt8(blob.dropFirst($0).prefix(2), radix: 16)! })
        }
        return try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["commit-tree", object("tree", tree), "-m", subject] + parents.flatMap { ["-p", $0] })
    }

    /// A name with every character past ASCII written as its number, since two names that look alike are equal as text.
    private static func spelled(_ name: String) -> String {
        name.unicodeScalars.map { $0.isASCII ? String($0) : "<\(String($0.value, radix: 16))>" }.joined()
    }
}
