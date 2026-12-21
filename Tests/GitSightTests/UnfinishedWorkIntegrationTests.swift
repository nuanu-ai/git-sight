import Foundation
import GitSightCore

enum UnfinishedWorkIntegrationTests {
    /// Work on the server is not done until it is in the default branch, here called trunk. A branch merged with a merge commit or
    /// squashed into one commit is done; one that never got there is unfinished and goes stale.
    static func testWorkNotInTheBaseBranchIsUnfinished() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "trunk", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "trunk"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        let daysAgo = { (days: Int) in
            let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(days) * 86_400))
            return ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date]
        }
        func commit(_ name: String, _ text: String, days: Int) throws {
            try text.write(to: repositoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", name])
            try runGit(in: repositoryURL, ["commit", "-m", "\(name): \(text)"], environment: daysAgo(days))
        }
        try commit("readme.txt", "start\n", days: 40)
        try commit("legacy-a.txt", "old\n", days: 40)
        try commit("legacy-b.txt", "old\n", days: 40)
        try commit("legacy-c.txt", "old\n", days: 40)
        try commit("run.sh", "echo run\n", days: 40)
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "trunk"])
        // The server says which branch is the default, as a clone records it.
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "trunk"])
        // An old main stays on the server beside it, as after a rename of the default branch.
        try runGit(in: repositoryURL, ["push", "origin", "trunk:main"])

        for (branch, days) in [("open", 20), ("merged", 30), ("squashed", 30)] {
            try runGit(in: repositoryURL, ["checkout", "-b", branch, "trunk"])
            try commit("\(branch).txt", "first\n", days: days)
            try commit("\(branch).txt", "first\nsecond\n", days: days)
            try runGit(in: repositoryURL, ["push", "-u", "origin", branch])
        }
        // The squashed branch also adds notes the base never touches again.
        try runGit(in: repositoryURL, ["checkout", "squashed"])
        try commit("squashed-notes.txt", "notes\n", days: 30)
        try runGit(in: repositoryURL, ["push", "origin", "squashed"])
        // Only the first of its two files is carried over to trunk, as a cherry-pick does.
        try runGit(in: repositoryURL, ["checkout", "-b", "partial", "trunk"])
        try commit("partial-a.txt", "a\n", days: 20)
        try commit("partial-b.txt", "b\n", days: 20)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "partial"])
        // Deleting a file is work too: each of these branches adds one file and deletes another.
        for (branch, deleted) in [("cleanup", "legacy-a.txt"), ("trimmed", "legacy-b.txt")] {
            try runGit(in: repositoryURL, ["checkout", "-b", branch, "trunk"])
            try commit("\(branch).txt", "first\n", days: 30)
            try runGit(in: repositoryURL, ["rm", "-q", deleted])
            try runGit(in: repositoryURL, ["commit", "-m", "Delete \(deleted)"], environment: daysAgo(30))
            try runGit(in: repositoryURL, ["push", "-u", "origin", branch])
        }
        // A branch that only deletes, never merged.
        try runGit(in: repositoryURL, ["checkout", "-b", "prune", "trunk"])
        try runGit(in: repositoryURL, ["rm", "-q", "legacy-c.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Delete legacy-c.txt"], environment: daysAgo(20))
        try runGit(in: repositoryURL, ["push", "-u", "origin", "prune"])
        // Making a script executable is work too, though not a line of it changes.
        try runGit(in: repositoryURL, ["checkout", "-b", "executable", "trunk"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repositoryURL.appendingPathComponent("run.sh").path)
        try runGit(in: repositoryURL, ["commit", "-am", "Make run.sh executable"], environment: daysAgo(20))
        try runGit(in: repositoryURL, ["push", "-u", "origin", "executable"])
        try runGit(in: repositoryURL, ["checkout", "trunk"])
        try runGit(in: repositoryURL, ["cherry-pick", "partial~1"], environment: daysAgo(19))
        // trunk takes the new file of cleanup but keeps the file it deleted.
        try runGit(in: repositoryURL, ["cherry-pick", "cleanup~1"], environment: daysAgo(19))
        // trimmed is squashed in whole, its deletion too, and trunk edits its new file again.
        try runGit(in: repositoryURL, ["merge", "--squash", "trimmed"])
        try runGit(in: repositoryURL, ["commit", "-m", "Squash trimmed"], environment: daysAgo(25))
        try commit("trimmed.txt", "first\nmore\n", days: 24)
        try runGit(in: repositoryURL, ["merge", "--no-ff", "merged", "-m", "Merge merged"], environment: daysAgo(25))
        try runGit(in: repositoryURL, ["merge", "--squash", "squashed"])
        try runGit(in: repositoryURL, ["commit", "-m", "Squash squashed"], environment: daysAgo(25))
        // trunk moves on after the squash, editing the squashed file again.
        try commit("squashed.txt", "first\nsecond\nthird\n", days: 24)
        try runGit(in: repositoryURL, ["push", "origin", "trunk"])
        // Deleted on the server after a squash merge git cannot see, with commits only here: a notice that
        // never turns into forgotten work, however old, and not stale unfinished work on top of that.
        try runGit(in: repositoryURL, ["checkout", "-b", "gone", "trunk"])
        try commit("gone.txt", "work\n", days: 70)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "gone"])
        try runGit(in: repositoryURL, ["push", "origin", "--delete", "gone"])
        try runGit(in: repositoryURL, ["fetch", "--prune"])
        // Started from the server's trunk, which makes origin/trunk its upstream, and pushed under its own name.
        try runGit(in: repositoryURL, ["checkout", "-b", "fix", "origin/trunk"])
        try commit("fix.txt", "fix\n", days: 1)
        try runGit(in: repositoryURL, ["push", "origin", "fix"])
        // Branches from trunk as it is now with nothing to merge: an empty commit, and a change taken back.
        try runGit(in: repositoryURL, ["checkout", "-b", "noop", "trunk"])
        try runGit(in: repositoryURL, ["commit", "--allow-empty", "-m", "Nothing"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "noop"])
        try runGit(in: repositoryURL, ["checkout", "-b", "undone", "trunk"])
        try commit("readme.txt", "start\nmore\n", days: 1)
        try runGit(in: repositoryURL, ["revert", "--no-edit", "HEAD"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "undone"])
        // A site published from a branch with no history in common with trunk: never merged, never unfinished.
        try runGit(in: repositoryURL, ["checkout", "--orphan", "pages"])
        try runGit(in: repositoryURL, ["rm", "-rq", "--cached", "."])
        try commit("index.html", "site\n", days: 90)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "pages"])
        try runGit(in: repositoryURL, ["checkout", "-f", "trunk"])
        try runGit(in: repositoryURL, ["clean", "-fdq"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let branches = Dictionary(uniqueKeysWithValues: snapshot.branches.map { ($0.name, $0) })
        try expectEqual(snapshot.baseBranch, "trunk", "the server's default branch is the base, whatever its name, an old main beside it")
        try expectEqual(branches["trunk"]?.isBase, true, "the local trunk is the base")
        try expectEqual(branches["open"]?.isBase, false, "a feature branch is not the base")
        try expectEqual(branches["open"]?.unmergedCommits, 2, "a branch never merged has its commits outside the base")
        try expectEqual(branches["merged"]?.unmergedCommits, 0, "a branch merged with a merge commit is in the base")
        try expectEqual(branches["squashed"]?.unmergedCommits, 0, "a branch squashed into the base is in it too, though the base edited it since")
        try expectEqual(branches["partial"]?.unmergedCommits, 2, "a branch the base has only part of is not merged")
        try expectEqual(branches["cleanup"]?.unmergedCommits, 2, "a branch whose deletion the base lacks is not merged")
        try expectEqual(branches["prune"]?.unmergedCommits, 1, "a branch that only deletes is not merged until the base deletes too")
        try expectEqual(branches["trimmed"]?.unmergedCommits, 0, "a branch squashed with its deletion is merged, though the base edited it since")
        try expectEqual(branches["executable"]?.unmergedCommits, 1, "a branch that only makes a script executable is not merged until the base does too")
        try expectEqual(branches["noop"]?.unmergedCommits, 0, "a branch of one empty commit has nothing to merge")
        try expectEqual(branches["undone"]?.unmergedCommits, 0, "nor has one that took its change back")
        try expectEqual(branches["fix"]?.isBase, false, "a branch that tracks the server's trunk is not the base")
        try expectEqual(branches["fix"]?.unmergedCommits, 1, "and its work is not in the base")
        try expectEqual(branches["pages"]?.isUnrelated, true, "a branch with no history in common with the base is apart from it")
        try expectEqual(snapshot.severity, .warning, "unfinished work left for 20 days is abandoned, though the server has it; a three-month-old site is not forgotten work")

        let now = Date()
        let days = { (count: Double) in now.addingTimeInterval(-count * 86_400) }
        try expectEqual(Severity(of: .unmerged, lastChanged: days(13), now: now), .attention, "unfinished work is in progress for two weeks")
        try expectEqual(Severity(of: .unmerged, lastChanged: days(15), now: now), .warning, "after two weeks it is abandoned")
        try expectEqual(Severity(of: .unmerged, lastChanged: days(61), now: now), .critical, "after two months it is forgotten")
        try expectEqual(Severity(of: .leftover, lastChanged: days(13), now: now), .clean, "a branch merged two weeks ago is normal cleanup lag")
        try expectEqual(Severity(of: .leftover, lastChanged: days(15), now: now), .warning, "older leftovers are clutter")
        try expectEqual(Severity(of: .leftover, lastChanged: days(400), now: now), .warning, "clutter loses nothing, so it is never forgotten work")
    }

    /// In a fork, work is merged into the repository it was forked from, not into the fork's own stale main.
    static func testForkMergesIntoTheRepositoryItForked() throws {
        let rootURL = scratchURL()
        let canonicalURL = rootURL.appendingPathComponent("canonical.git")
        let forkURL = rootURL.appendingPathComponent("fork.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", canonicalURL.path])
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", forkURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Start"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", forkURL.path])
        try runGit(in: repositoryURL, ["remote", "add", "upstream", canonicalURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["push", "upstream", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "feature"])
        try "start\nfeature\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["commit", "-am", "Feature"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        // The pull request lands in the canonical repository; the fork's main stays where it was.
        try runGit(in: repositoryURL, ["push", "upstream", "feature:main"])
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["fetch", "upstream"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "upstream", "main"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let feature = snapshot.branches.first { $0.name == "feature" }
        try expectEqual(feature?.unmergedCommits, 0, "a branch merged into the forked repository is done")
    }

    /// Merged branches younger than the cleanup lag are not work at all, so they give the repository no age.
    static func testFreshLeftoversGiveNoAge() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Start"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["branch", "done"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "done"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.severity, .clean, "a branch merged today is normal cleanup lag")
        try expectEqual(snapshot.oldestUnsavedWork, nil, "and the repository has no work to date")
    }

    /// A partial clone fetches missing trees from the server on demand, writing them into the repository.
    /// Reading branches must not: the clone keeps exactly the objects it had.
    static func testPartialClonesFetchNothing() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: originURL, ["init", "-b", "main"])
        try runGit(in: originURL, ["config", "user.name", "Test User"])
        try runGit(in: originURL, ["config", "user.email", "test@example.com"])
        try runGit(in: originURL, ["config", "uploadpack.allowFilter", "true"])
        try "start\n".write(to: originURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: originURL, ["add", "readme.txt"])
        try runGit(in: originURL, ["commit", "-m", "Start"])
        try runGit(in: originURL, ["checkout", "-b", "feature"])
        try "start\nfeature\n".write(to: originURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: originURL, ["commit", "-am", "Feature"])
        try runGit(in: originURL, ["checkout", "main"])
        try runGit(in: rootURL, ["clone", "--filter=tree:0", "--no-local", "file://\(originURL.path)", repositoryURL.path])
        try runGit(in: repositoryURL, ["branch", "feature", "origin/feature"])
        let objectsBefore = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["count-objects", "-v"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.branches.first { $0.name == "feature" }?.unmergedCommits, 1, "work it cannot compare file by file still counts as not merged")
        try expectEqual(try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["count-objects", "-v"]), objectsBefore, "inspecting a partial clone fetches no objects")
    }

    /// A merged branch someone is on, in the main worktree or under uncommitted edits, is in use, not left behind.
    /// One an agent's clean worktree still holds is.
    static func testBranchesInUseAreNotLeftovers() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let monthAgo = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-30 * 86_400))
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Start"], environment: ["GIT_AUTHOR_DATE": monthAgo, "GIT_COMMITTER_DATE": monthAgo])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        for name in ["held", "busy"] {
            try runGit(in: repositoryURL, ["worktree", "add", rootURL.appendingPathComponent(name).path, "-b", name])
        }
        try "edited\n".write(to: rootURL.appendingPathComponent("busy/readme.txt"), atomically: true, encoding: .utf8)
        // Just started from main, whose last commit is a month old.
        try runGit(in: repositoryURL, ["switch", "-c", "wip"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.leftoverBranches.map(\.name), ["held"], "only the branch in an idle worktree is left behind")
    }

    /// git prints each worktree's path as it is, newlines and all. A worktree whose folder has a newline in its name
    /// is read whole: its uncommitted edit counts, and its branch, in use, is not a leftover.
    static func testAWorktreeWithANewlineInItsNameIsReadWhole() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        let treeURL = rootURL.appendingPathComponent("held\ntree")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let old = ["GIT_AUTHOR_DATE": "2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE": "2000-01-01T00:00:00Z"]
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Start"], environment: old)
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["worktree", "add", "-b", "held", treeURL.path])
        try "edited\n".write(to: treeURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(
            snapshot.places.map { "\($0.worktree?.path.lastPathComponent ?? "-") \($0.branchName ?? "-"):" + $0.pieces.map { " \($0.kind)" }.joined() },
            ["repository main:", "held\ntree held: uncommitted"],
            "the worktree is read at its whole path, with its edit, and its branch is in use"
        )
    }

    /// The leftovers are what one task can clear across repositories: each merged branch past the cleanup lag,
    /// squash-merged ones included, with the linked worktree that holds one. A kept branch, one merged just now,
    /// an unmerged one and a merged one that still holds a stash are not among them.
    static func testLeftoversAreTheMergedBranchesThatCanGo() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        func commit(_ name: String, _ text: String, days: Int) throws {
            let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(days) * 86_400))
            try text.write(to: repositoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", name])
            try runGit(in: repositoryURL, ["commit", "-m", name], environment: ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date])
        }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try commit("readme.txt", "start\n", days: 40)
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        for (branch, days) in [("merged", 30), ("kept", 30), ("held", 30), ("squashed", 30), ("open", 30), ("fresh", 0), ("stashed", 30)] {
            try runGit(in: repositoryURL, ["checkout", "-b", branch, "main"])
            try commit("\(branch).txt", "first\n", days: days)
            try commit("\(branch).txt", "first\nsecond\n", days: days)
            try runGit(in: repositoryURL, ["push", "-u", "origin", branch])
            if branch == "stashed" {
                try "aside\n".write(to: repositoryURL.appendingPathComponent("stashed.txt"), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["stash", "push", "-m", "aside"])
            }
            try runGit(in: repositoryURL, ["checkout", "main"])
            switch branch {
            case "open": break
            case "squashed":
                try runGit(in: repositoryURL, ["merge", "--squash", branch])
                try runGit(in: repositoryURL, ["commit", "-m", "Squash \(branch)"])
            default:
                try runGit(in: repositoryURL, ["merge", "--no-ff", branch, "-m", "Merge \(branch)"])
            }
        }
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["worktree", "add", rootURL.appendingPathComponent("held-tree").path, "held"])
        let tip = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["rev-parse", "refs/heads/kept"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
            .keeping([KeptBranch(repository: repositoryURL, branch: "kept", tip: tip)])
        try expectEqual(
            snapshot.leftovers.map { "\($0.worktree?.path.lastPathComponent ?? "-") \($0.branchName ?? "-")" },
            ["held-tree held", "- merged", "- squashed"],
            "the merged branches that can go, the one a worktree holds with it, and none that holds other work"
        )
        try expectEqual(
            snapshot.leftovers.map(\.branch?.merged), [.inBase, .inBase, .sameChanges],
            "a branch whose commits main has is merged for certain; the squashed one only has its changes in main"
        )
    }

    /// A branch read once as unmerged is read again when the base takes it in: the answer for a branch
    /// stands only while neither it nor the base moves.
    static func testMergeIsReadAgainWhenTheBaseMoves() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "feature"])
        try commit("feature")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        try runGit(in: repositoryURL, ["switch", "main"])
        try commit("other")
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        let unmerged = { try RepositoryInspector().inspect(repositoryAt: repositoryURL).branches.first { $0.name == "feature" }?.unmergedCommits }
        try expectEqual(try unmerged(), 1, "the base has none of the branch yet")

        try runGit(in: repositoryURL, ["merge", "--squash", "feature"])
        try runGit(in: repositoryURL, ["commit", "-m", "Squash feature"])
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try expectEqual(try unmerged(), 0, "once the base squashes it in, the branch reads as merged")
    }

    /// A shallow clone cuts history where a branch and the base meet, so the branch looks apart from the
    /// base. Deepened, with neither branch moved, the branch is read again and is unmerged work.
    static func testDeepenedCloneIsReadAgain() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: originURL, ["init", "-b", "main"])
        try runGit(in: originURL, ["config", "user.name", "Test User"])
        try runGit(in: originURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: originURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: originURL, ["add", "readme.txt"])
        try runGit(in: originURL, ["commit", "-m", "Start"])
        try runGit(in: originURL, ["checkout", "-b", "feature"])
        try "start\nfeature\n".write(to: originURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: originURL, ["commit", "-am", "Feature"])
        try runGit(in: originURL, ["checkout", "main"])
        try runGit(in: rootURL, ["clone", "--depth", "1", "--no-single-branch", "file://\(originURL.path)", repositoryURL.path])
        try runGit(in: repositoryURL, ["branch", "feature", "origin/feature"])
        let feature = { try RepositoryInspector().inspect(repositoryAt: repositoryURL).branches.first { $0.name == "feature" } }
        try expectEqual(try feature()?.isUnrelated, true, "cut at one commit each, the branch and the base share no history")

        try runGit(in: repositoryURL, ["fetch", "--unshallow"])
        let deepened = try feature()
        try expectEqual(deepened?.isUnrelated, false, "deepened, they do")
        try expectEqual(deepened?.unmergedCommits, 1, "and the branch's commit is work the base lacks")
    }

    /// A branch file written by hand may name a file's contents, not a commit. git counts nothing for it,
    /// and the rest of the repository is read as usual.
    static func testBranchNamingNoCommitLeavesTheRestReadable() throws {
        let rootURL = scratchURL()
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Start"])
        let blob = try CommitTopologyIntegrationTests.gitOutput(in: repositoryURL, ["hash-object", "-w", "readme.txt"])
        try "\(blob)\n".write(to: repositoryURL.appendingPathComponent(".git/refs/heads/odd"), atomically: false, encoding: .utf8)

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.branches.map(\.name), ["main", "odd"], "every branch is listed")
        try expectEqual(snapshot.branches.first { $0.name == "odd" }?.unmergedCommits, 0, "a branch that names no commit holds no work")
    }

    /// The server's default branch is main, but pull requests land in staging and main takes them only at a release.
    /// Work is measured against staging: a branch holds only the commits staging lacks, one merged into staging
    /// is done, and the local main, the release line, is no work at all.
    static func testWorkLandsInTheIntegrationBranch() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "staging"])
        for number in 1...5 {
            try commit("pull-request-\(number)")
        }
        // A release merges staging into main, so main has a commit staging never gets.
        try runGit(in: repositoryURL, ["switch", "main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "staging~3", "-m", "Release"])
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "fix", "staging"])
        try commit("fix")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "fix"])
        try runGit(in: repositoryURL, ["switch", "staging"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "fix", "-m", "Merge fix"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "staging"])
        try runGit(in: repositoryURL, ["switch", "-c", "feature"])
        try commit("feature-one")
        try commit("feature-two")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "staging", "work is measured against the branch it lands in")
        try expectEqual(snapshot.branches.first { $0.name == "feature" }?.unmergedCommits, 2, "a branch holds only what staging lacks")
        try expectEqual(snapshot.branches.first { $0.name == "fix" }?.unmergedCommits, 0, "a branch merged into staging is done")
        try expectEqual(snapshot.unfinishedBranches.map(\.name), ["feature"], "the release line is not unfinished work")
    }

    /// A develop branch the team stopped using stays on the server. Work started from main is measured against main.
    static func testStaleIntegrationBranchIsNotTheBase() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "origin", "main:develop"])
        for number in 1...3 {
            try commit("change-\(number)")
        }
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "feature"])
        try commit("feature")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "main", "a develop branch behind main is not where work lands")
        try expectEqual(snapshot.branches.first { $0.name == "feature" }?.unmergedCommits, 1, "the branch holds its own commit")
    }

    /// A branch someone named dev holds work main never got. Its name does not make it a line work lands in.
    static func testBranchNamedLikeALineStillHoldsWork() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "dev"])
        for number in 1...3 {
            try commit("experiment-\(number)")
        }
        try runGit(in: repositoryURL, ["push", "-u", "origin", "dev"])
        try runGit(in: repositoryURL, ["switch", "-c", "feature", "main"])
        try commit("feature")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "main", "work started from main lands in main")
        try expectEqual(snapshot.branches.first { $0.name == "dev" }?.unmergedCommits, 3, "dev holds three commits main never got")
        try expectEqual(snapshot.unfinishedBranches.map(\.name), ["dev", "feature"], "both are unfinished")
    }

    /// Features start from main and are merged into staging for QA; staging takes main in now and then.
    /// Only main takes work for good, so a feature merged for QA alone, then fixed, is still unfinished.
    static func testStagingForQAIsNotTheBase() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["branch", "staging"])
        for name in ["checkout", "search"] {
            try runGit(in: repositoryURL, ["switch", "-c", name, "main"])
            try commit("\(name)-one")
            try commit("\(name)-two")
            try runGit(in: repositoryURL, ["push", "-u", "origin", name])
        }
        try runGit(in: repositoryURL, ["switch", "main"])
        try commit("hotfix")
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "staging"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "main", "-m", "Merge main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "checkout", "-m", "Merge checkout for QA"])
        try runGit(in: repositoryURL, ["push", "origin", "staging"])
        // QA found a bug; the fix goes on the feature, not on staging.
        try runGit(in: repositoryURL, ["switch", "checkout"])
        try commit("checkout-fix")
        try runGit(in: repositoryURL, ["push", "origin", "checkout"])
        try runGit(in: repositoryURL, ["switch", "main"])
        try runGit(in: repositoryURL, ["branch", "-D", "staging"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "main", "staging only tries work out")
        try expectEqual(snapshot.branches.first { $0.name == "checkout" }?.unmergedCommits, 3, "a feature merged for QA alone is not in main")
        try expectEqual(snapshot.unfinishedBranches.map(\.name), ["checkout", "search"], "both features are unfinished")
    }

    /// Every pull request has landed in staging and none is open. The branches left behind were started from
    /// staging and merged into it: done, though main takes them only at the next release.
    static func testBranchesMergedIntoTheIntegrationBranchAreDone() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "staging"])
        try commit("pull-request-1")
        try commit("pull-request-2")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "staging"])
        for name in ["fix-a", "fix-b"] {
            try runGit(in: repositoryURL, ["switch", "-c", name, "staging"])
            try commit(name)
            try runGit(in: repositoryURL, ["push", "-u", "origin", name])
            try runGit(in: repositoryURL, ["switch", "staging"])
            try runGit(in: repositoryURL, ["merge", "--no-ff", name, "-m", "Merge \(name)"])
        }
        try runGit(in: repositoryURL, ["push", "origin", "staging"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "staging", "the branches were started from staging")
        try expectEqual(snapshot.unfinishedBranches.map(\.name), [], "both landed where pull requests land")
    }

    /// One experiment was started from a long rewrite on dev; the rest of the work starts from main.
    /// One branch does not move the base, however far its line has gone.
    static func testOneBranchOnAFarLineDoesNotMoveTheBase() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "dev"])
        for number in 1...20 {
            try commit("rewrite-\(number)")
        }
        try runGit(in: repositoryURL, ["push", "-u", "origin", "dev"])
        try runGit(in: repositoryURL, ["switch", "-c", "spike"])
        try commit("spike")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "spike"])
        try runGit(in: repositoryURL, ["switch", "main"])
        for number in 1...3 {
            try commit("change-\(number)")
        }
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        for name in ["x1", "x2", "x3"] {
            try runGit(in: repositoryURL, ["switch", "-c", name, "main"])
            try commit(name)
            try runGit(in: repositoryURL, ["push", "-u", "origin", name])
        }
        try runGit(in: repositoryURL, ["switch", "main"])
        try runGit(in: repositoryURL, ["branch", "-D", "dev"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "main", "most work was started from main")
        try expectEqual(snapshot.branches.first { $0.name == "x1" }?.unmergedCommits, 1, "a feature holds its own commit")
    }

    /// Features land in develop. A hotfix goes straight into main, and develop takes it in later: until then
    /// the hotfix is done all the same.
    static func testHotfixMergedIntoTheDefaultBranchIsDone() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "develop"])
        try commit("develop-1")
        try commit("develop-2")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "develop"])
        try runGit(in: repositoryURL, ["switch", "-c", "feature"])
        try commit("feature")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        try runGit(in: repositoryURL, ["switch", "-c", "hotfix", "main"])
        try commit("hotfix")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "hotfix"])
        try runGit(in: repositoryURL, ["switch", "main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "hotfix", "-m", "Merge hotfix"])
        try runGit(in: repositoryURL, ["push", "origin", "main"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "develop", "features land in develop")
        try expectEqual(snapshot.branches.first { $0.name == "hotfix" }?.unmergedCommits, 0, "a hotfix in main is done")
        try expectEqual(snapshot.branches.first { $0.name == "hotfix" }?.merged, .inLine("main"), "in main, not yet in develop")
        try expectEqual(snapshot.unfinishedBranches.map(\.name), ["feature"], "the feature is not in develop yet")
    }

    /// The branch the server's HEAD names is the repository's own line, never a leftover, even when the base is
    /// another line: here develop is the default, main the release line, and no pushed branch says which one work
    /// starts from, so main is the base and develop sits behind it.
    static func testTheServersDefaultBranchIsNeverALeftover() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let old = ["GIT_AUTHOR_DATE": "2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE": "2000-01-01T00:00:00Z"]
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        for name in ["start", "release"] {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name], environment: old)
            if name == "start" { try runGit(in: repositoryURL, ["branch", "develop"]) }
        }
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main", "develop"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "develop"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "main", "with nothing to tell, main, the release line, is the base")
        try expectEqual(snapshot.places.flatMap(\.pieces).map(\.kind), [], "develop, the server's default branch, is not a leftover")
    }

    /// The server's default branch is develop, as git-flow repositories often set it. main is still the
    /// release line: neither it nor a hotfix it took is work.
    static func testDefaultOnDevelopKeepsMainAsTheReleaseLine() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        func commit(_ name: String, old: Bool = false) throws {
            try "\(name)\n".write(to: repositoryURL.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", "\(name).txt"])
            try runGit(in: repositoryURL, ["commit", "-m", name], environment: old ? ["GIT_AUTHOR_DATE": "2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE": "2000-01-01T00:00:00Z"] : [:])
        }
        try commit("start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "main"])
        try runGit(in: repositoryURL, ["switch", "-c", "develop"])
        try commit("develop-1")
        try commit("develop-2")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "develop"])
        try runGit(in: repositoryURL, ["switch", "-c", "feature"])
        try commit("feature")
        try runGit(in: repositoryURL, ["push", "-u", "origin", "feature"])
        try runGit(in: repositoryURL, ["switch", "-c", "hotfix", "main"])
        try commit("hotfix", old: true)
        try runGit(in: repositoryURL, ["push", "-u", "origin", "hotfix"])
        try runGit(in: repositoryURL, ["switch", "main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "hotfix", "-m", "Merge hotfix"])
        try runGit(in: repositoryURL, ["push", "origin", "main"])
        try runGit(in: repositoryURL, ["remote", "set-head", "origin", "develop"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, "develop", "features land in develop")
        try expectEqual(snapshot.branches.first { $0.name == "hotfix" }?.unmergedCommits, 0, "a hotfix in main is done")
        try expectEqual(snapshot.unfinishedBranches.map(\.name), ["feature"], "main is the release line, not work")
        // The old hotfix is in main alone, which is not the server's default: no task may call main that.
        guard let hotfix = snapshot.leftovers.first(where: { $0.branchName == "hotfix" }) else {
            throw TestFailure(description: "the old hotfix is a leftover: not found")
        }
        for (what, task) in [("its task", AgentTask.place(hotfix, in: snapshot)), ("the repository's task", AgentTask.repository(snapshot)),
                             ("the leftovers task", AgentTask.leftovers(in: [snapshot]))] {
            try expectEqual(task.contains("default branch"), false, "\(what) does not call main the default branch")
        }
    }

    /// Branches started from a side branch that main merged in later did not leave main's own line. Such a branch
    /// looks merged when main has its changes: squashed in and edited since, or a change taken back that main never
    /// kept. One whose change main never got stays open.
    static func testABranchFromAMergedSideBranchIsMergedOnlyWithItsChanges() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        func commit(_ changes: [String: String], _ message: String) throws {
            for (name, text) in changes {
                try text.write(to: repositoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
                try runGit(in: repositoryURL, ["add", name])
            }
            try runGit(in: repositoryURL, ["commit", "-m", message])
        }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try commit(["config.txt": "a\n", "parser.txt": "x\n", "kernel.txt": "k\n"], "Start")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main"])
        try runGit(in: repositoryURL, ["checkout", "-b", "side"])
        try commit(["kernel.txt": "k2\n", "config.txt": "s\n"], "Side work")
        for (branch, changes) in [("reworked", ["parser.txt": "y\n"]), ("followup", ["extra.txt": "h\n"]), ("undo", ["config.txt": "a\n"])] {
            try runGit(in: repositoryURL, ["checkout", "-b", branch, "side"])
            try commit(changes, branch)
        }
        // The side branch takes back its config change too before main merges it.
        try runGit(in: repositoryURL, ["checkout", "side"])
        try commit(["config.txt": "a\n"], "Take the config change back")
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["merge", "--no-ff", "side", "-m", "Merge side"])
        try runGit(in: repositoryURL, ["merge", "--squash", "reworked"])
        try runGit(in: repositoryURL, ["commit", "-m", "Squash reworked"])
        try commit(["parser.txt": "z\n"], "Edit the parser again")
        try runGit(in: repositoryURL, ["push", "origin", "main", "side", "reworked", "followup", "undo"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(
            ["reworked", "undo", "followup"].map { name in snapshot.branches.first { $0.name == name }.map { "\($0.unmergedCommits) \($0.merged.map { "\($0)" } ?? "-")" } },
            ["0 sameChanges", "0 sameChanges", "1 -"],
            "squashed in and edited since, or taken back as main has it, a branch looks merged; one main never got stays open"
        )
    }

    /// A base that has moved on by thousands of commits since a branch left it is read branch by branch. There too a
    /// squashed branch main edited again looks merged, and one main never got stays open.
    static func testALongHistoryStillFindsASquashedBranch() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        func commit(_ name: String, _ text: String) throws {
            try text.write(to: repositoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try runGit(in: repositoryURL, ["add", name])
            try runGit(in: repositoryURL, ["commit", "-m", "\(name): \(text)"])
        }
        try runGit(in: rootURL, ["init", "--bare", "-b", "main", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try commit("readme.txt", "start\n")
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        for branch in ["squashed", "open"] {
            try runGit(in: repositoryURL, ["checkout", "-b", branch, "main"])
            try commit("\(branch).txt", "first\n")
        }
        try runGit(in: repositoryURL, ["checkout", "main"])
        try runGit(in: repositoryURL, ["merge", "--squash", "squashed"])
        try runGit(in: repositoryURL, ["commit", "-m", "Squash squashed"])
        try commit("squashed.txt", "first\nsecond\n")
        // 5001 more commits on main, as a busy repository makes in a year.
        let stream = rootURL.appendingPathComponent("busy.stream")
        try (0...5000).map { number in
            "commit refs/heads/main\ncommitter Test User <test@example.com> \(1_600_000_000 + number) +0000\ndata 4\nbusy\n" + (number == 0 ? "from refs/heads/main^0\n" : "") + "\n"
        }.joined().write(to: stream, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["fast-import", "--quiet"]
        process.currentDirectoryURL = repositoryURL
        process.standardInput = try FileHandle(forReadingFrom: stream)
        try process.run()
        process.waitUntilExit()
        try expectEqual(process.terminationStatus, 0, "the busy history is written")
        try runGit(in: repositoryURL, ["reset", "--hard", "-q"])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "main", "squashed", "open"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(
            ["squashed", "open"].map { name in snapshot.branches.first { $0.name == name }.map { "\($0.unmergedCommits) \($0.merged.map { "\($0)" } ?? "-")" } },
            ["0 sameChanges", "1 -"],
            "the squashed branch looks merged though main edited it since; the open one stays open"
        )
    }

    /// A server whose default branch is neither main nor master, with no HEAD recorded, gives no base. Then nothing
    /// is merged or left behind: no branch is listed as work and no task offers to delete one.
    static func testWithoutABaseNothingIsMerged() throws {
        let rootURL = scratchURL()
        let originURL = rootURL.appendingPathComponent("origin.git")
        let repositoryURL = rootURL.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let old = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-40 * 86_400))
        try runGit(in: rootURL, ["init", "--bare", "-b", "trunk", originURL.path])
        try runGit(in: repositoryURL, ["init", "-b", "trunk"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "start\n".write(to: repositoryURL.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "readme.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Start"], environment: ["GIT_AUTHOR_DATE": old, "GIT_COMMITTER_DATE": old])
        try runGit(in: repositoryURL, ["branch", "feature"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", originURL.path])
        try runGit(in: repositoryURL, ["push", "-u", "origin", "trunk", "feature"])

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.baseBranch, nil, "the server records no default and has no main")
        try expectEqual(snapshot.places.flatMap(\.pieces).map(\.kind), [], "feature, level with trunk for 40 days, is not called merged")
        try expectEqual(AgentTask.leftovers(in: [snapshot]).contains("feature"), false, "and no task offers to delete it")
    }

    private static func scratchURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
    }
}
