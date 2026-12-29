import Foundation
import GitSightCore

enum RepositorySnapshotIntegrationTests {
    static func testReportsRepositoryObjectsWithoutChangingFilesystem() throws {
        let fileManager = FileManager.default
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rootURL = projectRoot
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("GitSightTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let originURL = rootURL.appendingPathComponent("origin.git", isDirectory: true)
        let repositoryURL = rootURL.appendingPathComponent("main", isDirectory: true)
        let otherURL = rootURL.appendingPathComponent("other", isDirectory: true)
        let linkedURL = rootURL.appendingPathComponent("linked", isDirectory: true)
        try fileManager.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])

        try runGit(in: rootURL, ["clone", originURL.path, otherURL.path])
        try runGit(in: otherURL, ["config", "user.name", "Other User"])
        try runGit(in: otherURL, ["config", "user.email", "other@example.com"])
        try "origin\n".write(to: otherURL.appendingPathComponent("origin.txt"), atomically: true, encoding: .utf8)
        try runGit(in: otherURL, ["add", "origin.txt"])
        try runGit(in: otherURL, ["commit", "-m", "Origin movement"])
        try runGit(in: otherURL, ["push"])

        try "local\n".write(to: repositoryURL.appendingPathComponent("local.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "local.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Local work"])
        try runGit(in: repositoryURL, ["fetch", "origin"])
        try runGit(in: repositoryURL, ["branch", "feature"])
        try runGit(in: repositoryURL, ["worktree", "add", linkedURL.path, "feature"])

        try "stashed\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["stash", "push", "-m", "saved work"])
        try "dirty\n".write(to: repositoryURL.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        try "linked dirty\n".write(to: linkedURL.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        // Remotes named by a shorthand that url.<base>.insteadOf expands; the longest matching prefix wins.
        try runGit(in: repositoryURL, ["config", "url.https://wrong.example/.insteadOf", "g"])
        try runGit(in: repositoryURL, ["config", "url.git@github.com:.insteadOf", "gh:"])
        try runGit(in: repositoryURL, ["remote", "set-url", "origin", "gh:example/git-sight.git"])

        let fingerprintBefore = try filesystemFingerprint(of: repositoryURL)
        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let fingerprintAfter = try filesystemFingerprint(of: repositoryURL)

        try expectEqual(snapshot.path, repositoryURL, "snapshot reports repository path")
        try expectEqual(snapshot.name, "main", "snapshot reports repository name")
        try expectEqual(snapshot.currentBranch, "main", "snapshot reports current branch")
        try expectEqual(snapshot.ahead, 1, "snapshot reports commits ahead of the local upstream ref")
        try expectEqual(snapshot.behind, 1, "snapshot reports commits behind the local upstream ref")
        try expectEqual(snapshot.dirtyFileCount, 1, "snapshot reports main worktree dirt")
        try expectEqual(snapshot.remoteWebURL, URL(string: "https://github.com/example/git-sight"), "snapshot expands the remote's shorthand and converts SSH to a web URL")

        let mainWorktree = snapshot.worktrees.first { $0.isMain }
        let linkedWorktree = snapshot.worktrees.first { $0.path == linkedURL }
        try expectEqual(mainWorktree?.branch, "main", "main worktree reports its branch")
        try expectEqual(mainWorktree?.dirtyFileCount, 1, "main worktree reports dirty files")
        try expectEqual(linkedWorktree?.branch, "feature", "linked worktree reports its branch")
        try expectEqual(linkedWorktree?.dirtyFileCount, 1, "linked worktree reports dirty files")
        try expectEqual(linkedWorktree?.isMain, false, "linked worktree is not marked main")

        let mainBranch = snapshot.branches.first { $0.name == "main" }
        let featureBranch = snapshot.branches.first { $0.name == "feature" }
        try expectEqual(mainBranch?.upstream, "origin/main", "branch reports its upstream")
        try expectEqual(mainBranch?.ahead, 1, "branch reports ahead count")
        try expectEqual(mainBranch?.behind, 1, "branch reports behind count")
        try expectEqual(mainBranch?.hasWorktree, true, "branch retains main worktree association")
        try expectEqual(featureBranch?.hasWorktree, true, "branch retains linked worktree association")
        try expectEqual(snapshot.stashes.count, 1, "snapshot reports stashes")
        try expectEqual(snapshot.stashes.first?.name, "stash@{0}", "stash reports its ref name")
        try expectEqual(snapshot.stashes.first?.message.contains("saved work"), true, "stash reports its message")
        try expectEqual(snapshot.lastActivity, snapshot.worktrees.compactMap(\.lastActivity).max(), "repository reports latest local worktree activity")
        try expectEqual(fingerprintAfter, fingerprintBefore, "inspection leaves every repository file and directory unchanged")

        // The link to the repository's page from each kind of remote URL; credentials in the URL never reach it.
        for (remote, page) in [
            ("https://agent:secret-token@example.com/team/app.git", "https://example.com/team/app"),
            ("http://example.com/team/app.git", "http://example.com/team/app"),
            ("ssh://git@example.com/team/app.git", "https://example.com/team/app")
        ] {
            try runGit(in: repositoryURL, ["remote", "set-url", "origin", remote])
            try expectEqual(try RepositoryInspector().inspect(repositoryAt: repositoryURL).remoteWebURL?.absoluteString, page, "the page of \(remote)")
        }
    }

    /// A remote's URL is any text. What names no server has no page, and what does is not misread for its marks.
    static func testAnyRemoteIsReadWithoutACrash() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com"])
            for (remote, page) in [
                ("@", nil), ("folder@", nil), ("@:", nil), ("git@:team/app", nil), (":", nil), ("github.com:", nil),
                ("../folder/with:colon", nil), ("/folder/a@b:c", nil), ("a b:team/app", nil), ("[::1]:team/app", nil), ("git://example.com/team/app.git", nil),
                ("https:///team/app", nil), ("file:///folder/app.git", nil),
                // A Windows drive, which git on a Mac has no use for.
                ("C:\\src\\repo.git", nil), ("C:/code/project.git", nil),
                // An accent after a mark, which Swift joins to it.
                ("folder/\u{301}a@example.com:team/app", nil), ("https://\u{301}example.com/team/app", nil),
                ("git@example.com:\u{301}team/a:b", "https://example.com/%CC%81team/a:b"),
                ("github.com:team/project.git", "https://github.com/team/project"),
                ("git@github.com:team/project.git", "https://github.com/team/project"),
                ("git@github.com:/team/project.git", "https://github.com/team/project"),
                ("git@example.com:team/a@b", "https://example.com/team/a@b"),
                ("git@example.com:team/what?now#here", "https://example.com/team/what%3Fnow%23here"),
                ("ssh://git@example.com:22/team/what%3Fnow%23here.git", "https://example.com/team/what%3Fnow%23here"),
                ("https://example.com/team%2Fgroup/app.git", "https://example.com/team%2Fgroup/app")
            ] as [(String, String?)] {
                try runGit(in: repositoryURL, ["config", "remote.origin.url", remote])
                try expectEqual(try RepositoryInspector().inspect(repositoryAt: repositoryURL).remoteWebURL?.absoluteString, page, "the page of \(remote)")
            }
        }
    }

    /// `url.<base>.insteadOf` rewrites a remote by its bytes, and the link leads to the server git would ask.
    static func testARemoteIsRewrittenAsGitRewritesIt() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            // The last looks like the remote and is another name; of the two that match, the longer wins.
            try """
            [remote "origin"]
            \turl = work:e\u{301}/app.git
            [url "https://short.example/"]
            \tinsteadOf = work:e
            [url "https://long.example/"]
            \tinsteadOf = work:e\u{301}
            [url "https://other.example/"]
            \tinsteadOf = work:\u{E9}/a

            """.write(to: repositoryURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
            try expectEqual(try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["remote", "get-url", "origin"]), "https://long.example//app.git", "git takes the longest that matches")
            try expectEqual(try RepositoryInspector().inspect(repositoryAt: repositoryURL).remoteWebURL?.absoluteString, "https://long.example//app", "and so does the link")
        }
    }

    /// The link to a commit's page is made of the owner and the repository alone, whatever else the remote's URL
    /// holds; a remote that names no such two leads to no page.
    static func testACommitsGitHubPageIsBuiltFromOwnerAndRepository() throws {
        try GitSafetyIntegrationTests.withRepository { repositoryURL, _ in
            let hash = String(repeating: "ab", count: 20)
            let page = "https://github.com/team/my.app-2_x/commit/\(hash)"
            try runGit(in: repositoryURL, ["remote", "add", "origin", "https://example.com"])
            for (remote, link) in [
                ("git@github.com:team/my.app-2_x.git", page),
                ("ssh://git@github.com:22/team/my.app-2_x", page),
                ("https://token@GitHub.com/team/my.app-2_x.git", page),
                ("http://github.com:8080/team/my.app-2_x.git/?tab=readme#top", page),
                ("https://github.com/team", nil),
                ("https://github.com/team/app/tree", nil),
                ("https://github.com/team/..", nil),
                ("https://github.com/team/.git", nil),
                ("https://github.com/team%2Fgroup/app", nil),
                // The Kelvin sign, which Swift takes for a K.
                ("https://github.com/team/%E2%84%AA", nil),
                ("https://github.com/team/app%3Fx=1", nil),
                ("https://github.com.example.com/team/app", nil),
                ("https://example.com/team/app", nil)
            ] as [(String, String?)] {
                try runGit(in: repositoryURL, ["remote", "set-url", "origin", remote])
                let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
                try expectEqual(snapshot.gitHubURL(ofCommit: hash)?.absoluteString, link, "a commit's page from \(remote)")
            }
        }
    }

    static func testEachBranchIsComparedWithItsOwnUpstream() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        let otherURL = rootURL.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        try "feature\n".write(to: repositoryURL.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "feature.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Pushed feature"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        try runGit(in: repositoryURL, ["checkout", "main"])

        try runGit(in: rootURL, ["clone", originURL.path, otherURL.path])
        try runGit(in: otherURL, ["config", "user.name", "Other User"])
        try runGit(in: otherURL, ["config", "user.email", "other@example.com"])
        for number in 1...2 {
            try "\(number)\n".write(to: otherURL.appendingPathComponent("origin-\(number).txt"), atomically: true, encoding: .utf8)
            try runGit(in: otherURL, ["add", "."])
            try runGit(in: otherURL, ["commit", "-m", "Origin movement \(number)"])
        }
        try runGit(in: otherURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["fetch", "origin"])
        try runGit(in: repositoryURL, ["tag", "main"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let main = snapshot.branches.first { $0.name == "main" }
        let feature = snapshot.branches.first { $0.name == "feature" }
        try expectEqual(main?.behind, 2, "checked-out branch sees its upstream move")
        try expectEqual(feature?.ahead, 0, "pushed feature has nothing ahead of its own upstream")
        try expectEqual(feature?.behind, 0, "feature is not compared with the checked-out branch's upstream")
        try expectEqual(main?.hasWorktree, true, "a tag named like the branch does not break its worktree link")
    }

    static func testMissingLinkedWorktreeDoesNotHideRepository() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let linkedURL = repositoryURL.deletingLastPathComponent().appendingPathComponent("linked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL.deletingLastPathComponent()) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["worktree", "add", "--detach", linkedURL.path])
        try FileManager.default.removeItem(at: linkedURL)

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.name, repositoryURL.lastPathComponent, "repository remains inspectable")
        try expectEqual(snapshot.worktrees.map(\.path), [repositoryURL], "missing worktree is omitted without pruning repository metadata")
    }

    static func testEmptiedLinkedWorktreeDoesNotHideRepository() throws {
        let repositoryURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let linkedURL = repositoryURL.deletingLastPathComponent().appendingPathComponent("linked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositoryURL.deletingLastPathComponent()) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["worktree", "add", "--detach", linkedURL.path])
        // What a cleaned-up agent worktree leaves behind: the folder, emptied, still registered.
        for name in try FileManager.default.contentsOfDirectory(atPath: linkedURL.path) {
            try FileManager.default.removeItem(at: linkedURL.appendingPathComponent(name))
        }

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.name, repositoryURL.lastPathComponent, "repository remains inspectable")
        try expectEqual(snapshot.worktrees.map(\.path), [repositoryURL], "a folder that is no longer a checkout is omitted")
    }

    static func testGitEnvironmentCannotRedirectInspection() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        let otherURL = rootURL.appendingPathComponent("other")
        let selectedURL = rootURL.appendingPathComponent("selected")
        for (url, branch) in [(otherURL, "other"), (selectedURL, "main")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try runGit(in: url, ["init", "-b", branch])
            try runGit(in: url, ["config", "user.name", "Test User"])
            try runGit(in: url, ["config", "user.email", "test@example.com"])
            try "initial\n".write(to: url.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
            try runGit(in: url, ["add", "tracked.txt"])
            try runGit(in: url, ["commit", "-m", "Initial"])
        }
        defer { try? FileManager.default.removeItem(at: rootURL) }
        setenv("GIT_DIR", otherURL.appendingPathComponent(".git").path, 1)
        setenv("GIT_WORK_TREE", otherURL.path, 1)
        defer {
            unsetenv("GIT_DIR")
            unsetenv("GIT_WORK_TREE")
        }

        let snapshot = try RepositoryInspector().inspect(repositoryAt: selectedURL)
        try expectEqual(snapshot.path, selectedURL, "snapshot retains selected repository path")
        try expectEqual(snapshot.currentBranch, "main", "inherited Git environment cannot redirect inspection to another repository")
    }
}

private func filesystemFingerprint(of rootURL: URL) throws -> String {
    var entries: [String] = []
    let keys: [URLResourceKey] = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        .fileSizeKey, .contentModificationDateKey
    ]
    let enumerator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [])!
    for case let url as URL in enumerator {
        let values = try url.resourceValues(forKeys: Set(keys))
        let relativePath = url.path.replacingOccurrences(of: rootURL.path, with: "")
        let modificationTime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        var entry = "\(relativePath)|dir=\(values.isDirectory == true)|link=\(values.isSymbolicLink == true)|size=\(values.fileSize ?? 0)|mtime=\(modificationTime)"
        if values.isRegularFile == true {
            entry += "|content=" + (try Data(contentsOf: url)).base64EncodedString()
        } else if values.isSymbolicLink == true {
            entry += "|destination=" + (try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
        }
        entries.append(entry)
    }
    return entries.sorted().joined(separator: "\n")
}
