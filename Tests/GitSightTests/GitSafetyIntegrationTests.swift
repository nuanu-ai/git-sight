import Foundation
import GitSightCore

enum GitSafetyIntegrationTests {
    static func testInspectionNeverRunsRepositoryHooks() throws {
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
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])

        let markerURL = rootURL.appendingPathComponent("hook-fired")
        let hookURL = rootURL.appendingPathComponent("fsmonitor.sh")
        try "#!/bin/sh\nprintf fired > '\(markerURL.path)'\n".write(to: hookURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hookURL.path)
        try runGit(in: repositoryURL, ["config", "core.fsmonitor", hookURL.path])

        _ = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "read-only inspection must not execute repository-controlled fsmonitor hooks")
    }

    /// A repository's config can name programs for git to run while reading: a signature checker,
    /// clean and smudge filters, the same again inside a submodule. Reading must start none of them.
    static func testReadingNeverRunsProgramsFromRepositoryConfig() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("repository")
        let submoduleSourceURL = rootURL.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: submoduleSourceURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let markerURL = rootURL.appendingPathComponent("program-ran")
        let programURL = rootURL.appendingPathComponent("program.sh")
        try "#!/bin/sh\ntouch '\(markerURL.path)'\ncat\n".write(to: programURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: programURL.path)

        for url in [repositoryURL, submoduleSourceURL] {
            try runGit(in: url, ["init", "-b", "main"])
            try runGit(in: url, ["config", "user.name", "Test User"])
            try runGit(in: url, ["config", "user.email", "test@example.com"])
            try "initial\n".write(to: url.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
            try runGit(in: url, ["add", "tracked.txt"])
            try runGit(in: url, ["commit", "-m", "Initial"])
        }
        try runGit(in: repositoryURL, ["-c", "protocol.file.allow=always", "submodule", "add", submoduleSourceURL.path, "library"])
        try "aaaa\n".write(to: repositoryURL.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        try "same\n".write(to: repositoryURL.appendingPathComponent("same.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "notes.md", "same.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Add library"])
        // The library moves twice: once in a commit of the repository, once more not yet committed.
        let submoduleURL = repositoryURL.appendingPathComponent("library")
        try runGit(in: submoduleURL, ["config", "user.name", "Test User"])
        try runGit(in: submoduleURL, ["config", "user.email", "test@example.com"])
        for step in ["two", "three"] {
            try "\(step)\n".write(to: submoduleURL.appendingPathComponent("\(step).txt"), atomically: true, encoding: .utf8)
            try runGit(in: submoduleURL, ["add", "\(step).txt"])
            try runGit(in: submoduleURL, ["commit", "-m", step])
            if step == "two" {
                try runGit(in: repositoryURL, ["add", "library"])
                try runGit(in: repositoryURL, ["commit", "-m", "Bump library"])
            }
        }

        // A commit that claims a signature makes git ask gpg.program to check it.
        let head = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["cat-file", "commit", "HEAD"])
        let signed = head.replacingOccurrences(of: "\n\n", with: "\ngpgsig -----BEGIN PGP SIGNATURE-----\n fake\n -----END PGP SIGNATURE-----\n\n")
        let objectURL = rootURL.appendingPathComponent("signed-commit")
        try signed.write(to: objectURL, atomically: true, encoding: .utf8)
        let signedHash = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["hash-object", "-t", "commit", "-w", objectURL.path])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(in: repositoryURL, ["update-ref", "refs/heads/main", signedHash])
        try runGit(in: repositoryURL, ["config", "gpg.program", programURL.path])
        try runGit(in: repositoryURL, ["config", "log.showSignature", "true"])

        // diff.submodule=diff makes git diff the library inside it, under the library's own config.
        try runGit(in: repositoryURL, ["config", "diff.submodule", "diff"])
        try runGit(in: submoduleURL, ["config", "diff.external", programURL.path])

        // Filters run when git compares a changed file with what it stored, here and in the submodule.
        // A driver may have an empty name: "filter=" in .gitattributes and [filter ""] in config.
        try "*.md filter=\n".write(to: repositoryURL.appendingPathComponent(".git/info/attributes"), atomically: true, encoding: .utf8)
        let configURL = repositoryURL.appendingPathComponent(".git/config")
        try (String(contentsOf: configURL, encoding: .utf8) + "[filter \"\"]\n\tclean = \(programURL.path)\n\tsmudge = \(programURL.path)\n")
            .write(to: configURL, atomically: true, encoding: .utf8)
        try "bbbb\n".write(to: repositoryURL.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        for (url, driver) in [(repositoryURL, "tidy"), (submoduleURL, "pretty")] {
            try "*.txt filter=\(driver)\n".write(to: url.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
            for key in ["clean", "smudge", "process"] {
                try runGit(in: url, ["config", "filter.\(driver).\(key)", programURL.path])
            }
            try runGit(in: url, ["config", "filter.\(driver).required", "true"])
            try "changed\n".write(to: url.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        }

        // A file touched but not changed makes porcelain git diff rewrite the index to note its new time.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: repositoryURL.appendingPathComponent("same.txt").path)
        let indexPath = repositoryURL.appendingPathComponent(".git/index").path
        let indexBefore = try FileManager.default.attributesOfItem(atPath: indexPath)

        let inspector = RepositoryInspector()
        _ = try inspector.inspect(repositoryAt: repositoryURL)
        let history = try inspector.repositoryHistory(in: repositoryURL)
        _ = try inspector.history(of: ["HEAD"], in: repositoryURL)
        _ = try inspector.changedFiles(in: repositoryURL, commit: history[0])
        _ = try inspector.diff(of: "library", in: history[0], repositoryURL: repositoryURL)
        _ = try inspector.diff(of: "tracked.txt", in: history[1], repositoryURL: repositoryURL)
        for path in ["tracked.txt", "notes.md", "library", "same.txt"] {
            _ = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: path), in: repositoryURL)
        }
        try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "reading a repository never runs a program its config names")
        let indexAfter = try FileManager.default.attributesOfItem(atPath: indexPath)
        try expectEqual(indexAfter[.systemFileNumber] as? Int, indexBefore[.systemFileNumber] as? Int, "reading a repository never rewrites its index")
        try expectEqual(indexAfter[.modificationDate] as? Date, indexBefore[.modificationDate] as? Date, "reading a repository never rewrites its index")
    }

    /// A commit's subject and its author's name are any text, control characters included. Whatever they hold,
    /// the history is the commits git has, and what it says about one never reaches git as an option:
    /// `--output=<path>` would write a file.
    static func testACommitsTextForgesNoCommit() throws {
        try withRepository { repositoryURL, rootURL in
            let markerURL = rootURL.appendingPathComponent("written")
            // What once separated the fields and the commits: the end of this commit, one that does not exist,
            // and the start of a third that takes what git prints next.
            let date = "2026-01-01T00:00:00Z"
            let forged = "\(date)\u{1F}\u{1F}\u{1E}+\u{1F}--output=\(markerURL.path)\u{1F}abc\u{1F}Forged\u{1F}Mallory\u{1F}\(date)\u{1F}--output=\(markerURL.path)\u{1F}\u{1E}+\u{1F}abc\u{1F}abc\u{1F}Rest"
            let forgedSubject = "Subject\u{1F}Mallory\u{1F}\(forged)"
            let forgedAuthor = "Mallory\u{1F}\(forged)\u{1F}Mallory"
            for (subject, author) in [("Plain", "Test User"), (forgedSubject, "Test User"), ("Author", forgedAuthor)] {
                try "\(subject)\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["add", "tracked.txt"])
                try runGit(in: repositoryURL, ["commit", "-m", subject], environment: ["GIT_AUTHOR_NAME": author])
            }
            let inspector = RepositoryInspector()
            for history in [try inspector.history(of: ["HEAD"], in: repositoryURL), try inspector.repositoryHistory(in: repositoryURL)] {
                for commit in history {
                    _ = try? inspector.changedFiles(in: repositoryURL, commit: commit)
                    _ = try? inspector.diff(of: "tracked.txt", in: commit, repositoryURL: repositoryURL)
                    _ = try? inspector.message(of: commit, in: repositoryURL)
                }
                try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "opening every commit writes no file")
                let commits = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-list", "HEAD"]).split(separator: "\n").map(String.init)
                try expectEqual(history.map(\.fullHash), commits, "the history is the commits git has")
                try expectEqual(history.map(\.subject), ["Author", forgedSubject, "Plain"], "a subject is shown whole")
                try expectEqual(history.map(\.author), [forgedAuthor, "Test User", "Test User"], "and so is an author's name")
            }
        }
    }

    /// A repository's own files decide what its server's HEAD and a branch's upstream are called. A name made to
    /// look like an option, or like the end of one branch and the start of another, is no branch and writes nothing.
    static func testARepositorysNamesAreNeverOptions() throws {
        try withRepository { repositoryURL, _ in
            for name in ["One", "Two"] {
                try "\(name)\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["add", "tracked.txt"])
                try runGit(in: repositoryURL, ["commit", "-m", name])
            }
            let head = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "HEAD"])
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/main", "HEAD"])
            try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/develop", "HEAD~1"])
            try runGit(in: repositoryURL, ["branch", "side", "HEAD~1"])
            // origin/HEAD points at a ref by an option's name, which git finds as a file in .git.
            let gitURL = repositoryURL.appendingPathComponent(".git")
            try head.write(to: gitURL.appendingPathComponent("--output=written-base"), atomically: true, encoding: .utf8)
            try "ref: --output=written-base\n".write(to: gitURL.appendingPathComponent("refs/remotes/origin/HEAD"), atomically: true, encoding: .utf8)
            // The fetch rule gives main an upstream by such a name, and side one with a made-up branch in it.
            let forged = "x\u{1F}\u{1E}\nrefs/heads/forged\u{1F}--output=written-tip\u{1F}\u{1F}\u{1F}\u{1F}\u{1F}\u{1F}"
            try runGit(in: repositoryURL, ["config", "remote.origin.fetch", "refs/heads/main:--output=written-upstream"])
            try runGit(in: repositoryURL, ["config", "--add", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"])
            for (branch, merge) in [("main", "main"), ("side", forged)] {
                try runGit(in: repositoryURL, ["config", "branch.\(branch).remote", "origin"])
                try runGit(in: repositoryURL, ["config", "branch.\(branch).merge", "refs/heads/\(merge)"])
            }
            let names = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["for-each-ref", "--format=%(symref)%(upstream)", "refs/heads", "refs/remotes/origin/HEAD"])
            try expectEqual(names, "--output=written-upstream\nrefs/remotes/origin/\(forged)\n--output=written-base", "git itself takes the names")

            let inspector = RepositoryInspector()
            var branches: [String] = []
            var base: String?
            var subjects: [[String]] = []
            // What goes wrong here must not hide a file written on the way.
            let read = Result {
                let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
                (branches, base) = (snapshot.branches.map(\.name), snapshot.baseRef)
            }
            for everyBranch in [true, false] {
                subjects.append((try? inspector.repositoryHistory(in: repositoryURL, everyBranch: everyBranch, base: base).map(\.subject)) ?? [])
            }
            let written = try FileManager.default.contentsOfDirectory(atPath: repositoryURL.path).filter { $0.hasPrefix("written") }
            try expectEqual(written, [], "reading the repository writes no file")
            try read.get()
            try expectEqual(branches, ["main", "side"], "the branches are the ones git has")
            try expectEqual(base, "refs/remotes/origin/main", "the base is a branch of the server")
            try expectEqual(subjects, [["Two", "One"], ["Two", "One"]], "the graph is drawn whole")
        }
    }

    /// Config may call an upstream anything, a revision that git works out included. The graph of checked-out
    /// branches follows an upstream that is a branch, and shows no commit an expression picks.
    static func testAnUpstreamIsAReferenceNotAnExpression() throws {
        try withRepository { repositoryURL, _ in
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Shown"])
            try runGit(in: repositoryURL, ["switch", "-c", "other"])
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Hidden"])
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Tip"])
            try runGit(in: repositoryURL, ["switch", "main"])
            try runGit(in: repositoryURL, ["config", "branch.main.remote", "."])
            func shown(upstream: String) throws -> [String] {
                try runGit(in: repositoryURL, ["config", "branch.main.merge", upstream])
                return try RepositoryInspector().repositoryHistory(in: repositoryURL, everyBranch: false).map(\.subject)
            }
            try expectEqual(Set(try shown(upstream: "refs/heads/other")), ["Shown", "Hidden", "Tip"], "an upstream branch is in the graph")
            for expression in ["refs/heads/other~1", "refs/heads/other^{/Hidden}", "refs/heads/other@{0}", "refs/heads/main..refs/heads/other"] {
                try expectEqual(try shown(upstream: expression), ["Shown"], "\(expression) names no branch")
            }
        }
    }

    /// The base's name goes nowhere near git's format strings: `%(signature)` in one runs gpg.program, which the
    /// repository's config chooses.
    static func testABaseNamedLikeAFormatRunsNothing() throws {
        try withRepository { repositoryURL, rootURL in
            let markerURL = rootURL.appendingPathComponent("program-ran")
            let programURL = rootURL.appendingPathComponent("gpg.sh")
            try "#!/bin/sh\ntouch '\(markerURL.path)'\nexit 1\n".write(to: programURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: programURL.path)
            try runGit(in: repositoryURL, ["config", "gpg.program", programURL.path])
            try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Start"])
            let start = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines)
            // A commit that says it is signed, so there is a signature to check.
            try "work\n".write(to: repositoryURL.appendingPathComponent("work.txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "work.txt"])
            let tree = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["write-tree"]).trimmingCharacters(in: .newlines)
            let commitURL = rootURL.appendingPathComponent("commit")
            try """
            tree \(tree)
            parent \(start)
            author T <t@example.com> 1700000000 +0000
            committer T <t@example.com> 1700000000 +0000
            gpgsig -----BEGIN PGP SIGNATURE-----
             \u{20}
             x
             -----END PGP SIGNATURE-----

            Signed

            """.write(to: commitURL, atomically: true, encoding: .utf8)
            let signed = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["hash-object", "-t", "commit", "-w", commitURL.path]).trimmingCharacters(in: .newlines)
            let base = "refs/remotes/origin/x)%(signature"
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            // The name's first part is a branch of its own, with nothing for topic to bring.
            for (ref, commit) in [("refs/heads/topic", signed), ("refs/remotes/origin/topic", signed), ("refs/remotes/origin/x", signed), (base, start)] {
                try runGit(in: repositoryURL, ["update-ref", ref, commit])
            }
            try runGit(in: repositoryURL, ["symbolic-ref", "refs/remotes/origin/HEAD", base])

            let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
            try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "no program from the repository's config ran")
            try expectEqual(snapshot.baseRef, base, "the base is the branch the server's HEAD names")
            try expectEqual(snapshot.branches.first { $0.name == "topic" }?.unmergedCommits, 1, "a branch's commits are counted against that base")
        }
    }

    /// git tells filters apart by the bytes of their names. Two that look alike, one that is no text at all, and one
    /// whose first character is an accent, which Swift joins to the dot before it, are each switched off.
    static func testFiltersThatLookAlikeAreEachSwitchedOff() throws {
        try withRepository { repositoryURL, rootURL in
            let names = [Data("\u{E9}".utf8), Data("e\u{301}".utf8), Data([0xFF]), Data("\u{301}x".utf8)]
            let files = names.indices.map { CommitFileSnapshot(status: "M", path: "file\($0).txt") }
            let pictureURL = repositoryURL.appendingPathComponent("picture.png")
            func write(_ text: String) throws {
                for file in files { try "\(text)\n".write(to: repositoryURL.appendingPathComponent(file.path), atomically: true, encoding: .utf8) }
            }
            var (attributes, config) = (Data(), try Data(contentsOf: repositoryURL.appendingPathComponent(".git/config")))
            for (index, name) in names.enumerated() {
                attributes += Data("\(files[index].path) filter=".utf8) + name + Data("\n".utf8)
                config += Data("[filter \"".utf8) + name + Data("\"]\n\tclean = touch '\(rootURL.path)/ran\(index)'; cat\n\trequired = true\n".utf8)
            }
            attributes += Data("picture.png filter=".utf8) + names[3] + Data("\n".utf8)
            try write("before")
            try ImageDiffIntegrationTests.picture(3, 2).write(to: pictureURL)
            try attributes.write(to: repositoryURL.appendingPathComponent(".gitattributes"))
            try runGit(in: repositoryURL, ["add", "."])
            try runGit(in: repositoryURL, ["commit", "-m", "Files"])
            try config.write(to: repositoryURL.appendingPathComponent(".git/config"))
            // As long as before: git compares the content, through the filter.
            try write("after!")
            try ImageDiffIntegrationTests.picture(5, 4).write(to: pictureURL)

            let inspector = RepositoryInspector()
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            let picture = try inspector.uncommittedDiff(of: CommitFileSnapshot(status: "M", path: "picture.png"), in: repositoryURL)
            let diffs = try files.map { try inspector.uncommittedDiff(of: $0, in: repositoryURL).lines.filter { $0.kind == .added }.map(\.text) }
            let ran = try FileManager.default.contentsOfDirectory(atPath: rootURL.path).filter { $0.hasPrefix("ran") }.sorted()
            try expectEqual(ran, [], "no filter from the repository's config ran")
            try expectEqual(snapshot.dirtyFileCount, 5, "the files are still seen as changed")
            try expectEqual(diffs, Array(repeating: ["after!"], count: 4), "and shown as they are on disk")
            try expectEqual(ImageDiffIntegrationTests.describe(picture), "3x2 -> 5x4", "a picture too")
        }
    }

    /// A file may be named like a commit or a branch, and git then asks which one is meant unless it is told.
    static func testAFileNamedLikeARevisionHidesNothing() throws {
        try withRepository { repositoryURL, rootURL in
            func commit(_ name: String, _ file: String, in url: URL? = nil) throws {
                let url = url ?? repositoryURL
                try "\(name)\n".write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8)
                try runGit(in: url, ["add", file])
                try runGit(in: url, ["commit", "-m", name])
            }
            try commit("Start", "start.txt")
            for (branch, file) in [("topic", "topic.txt"), ("done", "done.txt")] {
                try runGit(in: repositoryURL, ["switch", "-c", branch, "main"])
                try commit("Work", file)
            }
            try runGit(in: repositoryURL, ["switch", "main"])
            // main takes done as a squash merge does, and moves on.
            try "Work\n".write(to: repositoryURL.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "done.txt"])
            try runGit(in: repositoryURL, ["commit", "-m", "Squashed"])
            try commit("Later", "later.txt")
            let looseURL = rootURL.appendingPathComponent("loose")
            try runGit(in: repositoryURL, ["worktree", "add", "--detach", looseURL.path])
            try commit("Loose", "loose.txt", in: looseURL)
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com/demo.git"])
            for branch in ["main", "topic", "done"] { try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(branch)", branch]) }
            let refs = ["refs/heads/main", "refs/heads/topic", "refs/heads/done", "refs/remotes/origin/main"]
            let hashes = try CommitTopologyIntegrationTests.gitOutput(in: looseURL, ["rev-list", "--all", "HEAD"]).split(separator: "\n").map(String.init)
            for name in refs + hashes {
                let fileURL = repositoryURL.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "a file\n".write(to: fileURL, atomically: true, encoding: .utf8)
            }

            let inspector = RepositoryInspector()
            let files = try inspector.repositoryHistory(in: repositoryURL).map { "\($0.subject): \(try inspector.changedFiles(in: repositoryURL, commit: $0).map(\.path).joined())" }
            try expectEqual(Set(files), ["Start: start.txt", "Work: topic.txt", "Work: done.txt", "Squashed: done.txt", "Later: later.txt", "Loose: loose.txt"], "every commit lists its files")
            let snapshot = try inspector.inspect(repositoryAt: repositoryURL)
            try expectEqual(snapshot.branches.map { "\($0.name) \($0.unmergedCommits) \($0.merged == .sameChanges)" }, ["done 0 true", "main 0 false", "topic 1 false"], "branches are compared with the base")
            let loose = snapshot.worktrees.first { !$0.isMain }
            try expectEqual(loose?.unpushedCommits, 1, "a worktree on no branch has its commits counted")
            try expectEqual(loose?.lastActivity == nil, false, "and dated")
            try runGit(in: repositoryURL, ["remote", "remove", "origin"])
            try expectEqual(try inspector.inspect(repositoryAt: repositoryURL).branches.map(\.unpushedCommits), [2, 3, 2], "without a server every commit is only here")
        }
    }

    /// Whoever hands the inspector a commit, a stash or a line of history that is an option gets an error, not git's answer.
    static func testAnOptionIsNoRevision() throws {
        try withRepository { repositoryURL, rootURL in
            try "one\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "tracked.txt"])
            try runGit(in: repositoryURL, ["commit", "-m", "One"])
            let head = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines)
            // git shows the newest stash when its argument is an option, so there has to be one.
            try "two\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["stash"])
            let markerURL = rootURL.appendingPathComponent("written")
            let option = "--output=\(markerURL.path)"
            func commit(_ hash: String, parents: [String] = []) -> CommitSnapshot {
                CommitSnapshot(fullHash: hash, shortHash: "abc", subject: "Forged", author: "Mallory", date: Date(), parents: parents, refs: [])
            }
            let inspector = RepositoryInspector()
            let file = CommitFileSnapshot(status: "M", path: "tracked.txt")
            let calls: [(String, () throws -> Void)] = [
                ("a commit's files", { _ = try inspector.changedFiles(in: repositoryURL, commit: commit(option)) }),
                ("a commit's diff", { _ = try inspector.diff(of: "tracked.txt", in: commit(option), repositoryURL: repositoryURL) }),
                ("a picture's parent", { _ = try inspector.diff(of: "logo.png", in: commit(head, parents: [option]), repositoryURL: repositoryURL) }),
                ("a commit's message", { _ = try inspector.message(of: commit(option), in: repositoryURL) }),
                ("a stash's files", { _ = try inspector.stashFiles(in: repositoryURL, stash: option) }),
                ("a stash's diff", { _ = try inspector.stashDiff(of: file, stash: option, in: repositoryURL) }),
                ("a line of history", { _ = try inspector.history(in: repositoryURL, revisions: [option]) }),
                ("the base", { _ = try inspector.repositoryHistory(in: repositoryURL, everyBranch: false, base: option) })
            ]
            for (name, call) in calls {
                var refused = false
                do { try call() } catch { refused = true }
                try expectEqual(refused, true, "\(name) by an option's name is refused")
                try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "\(name) by an option's name writes no file")
            }
        }
    }

    /// A linked worktree may carry config of its own (`git config --worktree`). A filter defined only there runs
    /// no more than one in the repository's config when the repository is read.
    static func testAWorktreesOwnConfigRunsNoProgram() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("repository")
        let linkedURL = rootURL.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let markerURL = rootURL.appendingPathComponent("program-ran")
        let programURL = rootURL.appendingPathComponent("program.sh")
        try "#!/bin/sh\ntouch '\(markerURL.path)'\ncat\n".write(to: programURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: programURL.path)
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "side", linkedURL.path])
        try runGit(in: repositoryURL, ["config", "extensions.worktreeConfig", "true"])
        try "*.txt filter=own\n".write(to: linkedURL.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        for key in ["clean", "smudge"] {
            try runGit(in: linkedURL, ["config", "--worktree", "filter.own.\(key)", programURL.path])
        }
        // As long as before: git compares the content, through the filter.
        try "changed\n".write(to: linkedURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.worktrees.map(\.dirtyFileCount), [0, 2], "the linked worktree's changed file and its .gitattributes are read")
        try expectEqual(FileManager.default.fileExists(atPath: markerURL.path), false, "reading it never runs the program its own config names")
    }

    /// Filters from the user's own git config, such as Git LFS, are the user's choice and keep working:
    /// a file only touched is not reported as changed.
    static func testFiltersTheUserSetUpStillApply() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let homeURL = rootURL.appendingPathComponent("home")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try "[filter \"upper\"]\n\tclean = tr a-z A-Z\n\tsmudge = cat\n".write(to: homeURL.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        // git reads the user's config from HOME, and from XDG_CONFIG_HOME when set.
        let saved = ["HOME", "XDG_CONFIG_HOME"].map { ($0, ProcessInfo.processInfo.environment[$0]) }
        setenv("HOME", homeURL.path, 1)
        setenv("XDG_CONFIG_HOME", homeURL.path, 1)
        defer {
            for (name, value) in saved {
                if let value { setenv(name, value, 1) } else { unsetenv(name) }
            }
        }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "*.dat filter=upper\n".write(to: repositoryURL.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        let fileURL = repositoryURL.appendingPathComponent("f.dat")
        try "hello\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", ".gitattributes", "f.dat"])
        try runGit(in: repositoryURL, ["commit", "-m", "Data"])
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: fileURL.path)

        try expectEqual(try RepositoryInspector().uncommittedFiles(in: repositoryURL), [], "a file only touched under the user's own filter is unchanged")
    }

    static func testGoneUpstreamDoesNotHideRepository() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repositoryURL, ["config", "branch.main.remote", "origin"])
        try runGit(in: repositoryURL, ["config", "branch.main.merge", "refs/heads/main"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])

        try runGit(in: repositoryURL, ["branch", "side"])
        try runGit(in: repositoryURL, ["config", "branch.side.remote", "origin"])
        try runGit(in: repositoryURL, ["config", "branch.side.merge", "refs/heads/side"])

        // A branch deleted on the server after its PR is merged is routine, so it must stay visible.
        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.branches.map(\.name), ["main", "side"], "branches with a deleted upstream stay visible")
        try expectEqual(snapshot.currentBranch, "main", "repository with a deleted upstream on HEAD is still inspected")
    }

    static func withRepository(_ body: (_ repositoryURL: URL, _ rootURL: URL) throws -> Void) throws {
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
        try body(repositoryURL, rootURL)
    }
}
